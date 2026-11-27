using System.Buffers.Binary;
using System.Text;

namespace YunHai;

/// <summary>
/// 把 MP4 视频里的音轨原样（不重新编码、无损）取出来，存成 .m4a。
/// 做法：保留音轨的描述信息，只把音频数据块按顺序拷贝到新文件，并改写数据块位置表（stco/co64）。
/// 不依赖 ffmpeg，也不依赖 Windows 的解码器。
/// </summary>
public static class AudioExtractor
{
    sealed class Box
    {
        public string Type = "";
        public long Start;      // 盒子在文件中的起始位置
        public long HeaderSize;
        public long Size;       // 含头部
        public long DataStart => Start + HeaderSize;
        public long End => Start + Size;
    }

    public static async Task ExtractAudio(string video, string output, CancellationToken ct)
    {
        try
        {
            await Task.Run(() => Extract(video, output, ct), ct);
        }
        catch (OperationCanceledException) { HttpDownloader.TryDelete(output); throw; }
        catch (AppError) { HttpDownloader.TryDelete(output); throw; }
        catch (Exception ex)
        {
            HttpDownloader.TryDelete(output);
            throw new AppError("提取音频失败：" + ex.Message);
        }
    }

    static void Extract(string video, string output, CancellationToken ct)
    {
        using var fs = new FileStream(video, FileMode.Open, FileAccess.Read, FileShare.Read, 1 << 16);
        var top = ReadChildren(fs, 0, fs.Length);
        if (top.Any(b => b.Type == "moof"))
            throw new AppError("提取音频失败：这个视频是分段格式（fragmented MP4），暂不支持。");
        var moov = top.FirstOrDefault(b => b.Type == "moov")
            ?? throw new AppError("无法读取下载的视频：文件里没有 moov 信息，可能不是 MP4。");

        var moovBytes = ReadBytes(fs, moov.Start, moov.Size);
        var moovChildren = ReadChildren(moovBytes, moov.HeaderSize, moov.Size);

        // 找到第一条音轨
        Box? audioTrak = null;
        foreach (var t in moovChildren.Where(b => b.Type == "trak"))
        {
            var hdlr = Find(moovBytes, t, "mdia", "hdlr");
            // hdlr: version/flags(4) + pre_defined(4) + handler_type(4)
            if (hdlr != null && Encoding.ASCII.GetString(moovBytes, (int)hdlr.DataStart + 8, 4) == "soun")
            {
                audioTrak = t;
                break;
            }
        }
        if (audioTrak == null)
            throw new AppError("这个视频没有音轨，无法提取音频。");

        // 新的 moov：除了其他轨道和 iods 以外原样保留
        var newMoov = new MemoryStream();
        newMoov.Write(new byte[8]); // 头部稍后填
        long trakPosInNew = -1;
        foreach (var c in moovChildren)
        {
            if (c.Type == "iods") continue;
            if (c.Type == "trak" && c != audioTrak) continue;
            if (c == audioTrak) trakPosInNew = newMoov.Position;
            newMoov.Write(moovBytes, (int)c.Start, (int)c.Size);
        }
        var nm = newMoov.ToArray();
        BinaryPrimitives.WriteUInt32BigEndian(nm.AsSpan(0), (uint)nm.Length);
        Encoding.ASCII.GetBytes("moov").CopyTo(nm, 4);

        // 在新 moov 里重新定位音轨的样本表
        var trakNew = ReadBoxAt(nm, trakPosInNew);
        var stbl = Find(nm, trakNew, "mdia", "minf", "stbl")
            ?? throw new AppError("提取音频失败：音轨缺少样本表（stbl）。");
        var stblChildren = ReadChildren(nm, stbl.DataStart, stbl.End);
        var stsz = stblChildren.FirstOrDefault(b => b.Type == "stsz");
        var stsc = stblChildren.FirstOrDefault(b => b.Type == "stsc");
        var stco = stblChildren.FirstOrDefault(b => b.Type == "stco" || b.Type == "co64");
        if (stsz == null || stsc == null || stco == null)
            throw new AppError("提取音频失败：音轨的样本表格式不支持。");

        // 样本大小
        int p = (int)stsz.DataStart + 4;
        uint uniformSize = BE32(nm, p);
        uint sampleCount = BE32(nm, p + 4);
        long SampleSize(long i) => uniformSize != 0 ? uniformSize : BE32(nm, p + 8 + (int)(i * 4));

        // 数据块位置
        int q = (int)stco.DataStart + 4;
        uint chunkCount = BE32(nm, q);
        bool is64 = stco.Type == "co64";

        // 每个数据块有几个样本（stsc）
        int r = (int)stsc.DataStart + 4;
        uint stscCount = BE32(nm, r);
        var chunkSizes = new long[chunkCount];
        long sampleIndex = 0;
        for (uint e = 0; e < stscCount; e++)
        {
            uint firstChunk = BE32(nm, r + 4 + (int)(e * 12));
            uint perChunk = BE32(nm, r + 8 + (int)(e * 12));
            uint nextFirst = e + 1 < stscCount ? BE32(nm, r + 4 + (int)((e + 1) * 12)) : chunkCount + 1;
            for (uint ch = firstChunk; ch < nextFirst && ch <= chunkCount; ch++)
            {
                long size = 0;
                for (uint s = 0; s < perChunk && sampleIndex < sampleCount; s++, sampleIndex++)
                    size += SampleSize(sampleIndex);
                chunkSizes[ch - 1] = size;
            }
        }
        long totalData = chunkSizes.Sum();
        if (totalData <= 0) throw new AppError("提取音频失败：音轨是空的。");

        var ftyp = MakeFtyp();
        bool bigMdat = totalData + 8 > uint.MaxValue;
        long mdatHeader = bigMdat ? 16 : 8;
        long dataStart = ftyp.Length + nm.Length + mdatHeader;
        if (!is64 && dataStart + totalData > uint.MaxValue)
            throw new AppError("提取音频失败：音频过大。");

        // 改写数据块位置
        long off = dataStart;
        for (long i = 0; i < chunkCount; i++)
        {
            if (is64) BinaryPrimitives.WriteUInt64BigEndian(nm.AsSpan(q + 4 + (int)(i * 8)), (ulong)off);
            else BinaryPrimitives.WriteUInt32BigEndian(nm.AsSpan(q + 4 + (int)(i * 4)), (uint)off);
            off += chunkSizes[i];
        }

        // 写文件：先读旧位置（改写前已在 chunkOffsets 中读取，这里重新从原 moov 读）
        var origStbl = Find(moovBytes, audioTrak, "mdia", "minf", "stbl")!;
        var origStco = ReadChildren(moovBytes, origStbl.DataStart, origStbl.End).First(b => b.Type == stco.Type);
        int oq = (int)origStco.DataStart + 4;
        long OrigOffset(long i) => is64 ? (long)BE64(moovBytes, oq + 4 + (int)(i * 8)) : BE32(moovBytes, oq + 4 + (int)(i * 4));

        using var outFs = new FileStream(output, FileMode.Create, FileAccess.Write, FileShare.None, 1 << 16);
        outFs.Write(ftyp);
        outFs.Write(nm);
        var hdr = new byte[mdatHeader];
        if (bigMdat)
        {
            BinaryPrimitives.WriteUInt32BigEndian(hdr, 1);
            Encoding.ASCII.GetBytes("mdat").CopyTo(hdr, 4);
            BinaryPrimitives.WriteUInt64BigEndian(hdr.AsSpan(8), (ulong)(totalData + 16));
        }
        else
        {
            BinaryPrimitives.WriteUInt32BigEndian(hdr, (uint)(totalData + 8));
            Encoding.ASCII.GetBytes("mdat").CopyTo(hdr, 4);
        }
        outFs.Write(hdr);
        var buf = new byte[1 << 16];
        for (long i = 0; i < chunkCount; i++)
        {
            ct.ThrowIfCancellationRequested();
            long src = OrigOffset(i), left = chunkSizes[i];
            if (src < 0 || src + left > fs.Length) throw new AppError("提取音频失败：视频文件不完整。");
            fs.Position = src;
            while (left > 0)
            {
                int n = fs.Read(buf, 0, (int)Math.Min(buf.Length, left));
                if (n <= 0) throw new AppError("提取音频失败：视频文件不完整。");
                outFs.Write(buf, 0, n);
                left -= n;
            }
        }
    }

    static byte[] MakeFtyp()
    {
        var b = new byte[8 + 8 + 4 * 3];
        BinaryPrimitives.WriteUInt32BigEndian(b, (uint)b.Length);
        Encoding.ASCII.GetBytes("ftypM4A ").CopyTo(b, 4);
        // minor_version = 0
        Encoding.ASCII.GetBytes("M4A mp42isom").CopyTo(b, 16);
        return b;
    }

    static uint BE32(byte[] b, int i) => BinaryPrimitives.ReadUInt32BigEndian(b.AsSpan(i));
    static ulong BE64(byte[] b, int i) => BinaryPrimitives.ReadUInt64BigEndian(b.AsSpan(i));

    static byte[] ReadBytes(Stream s, long start, long size)
    {
        if (size > int.MaxValue) throw new AppError("无法读取下载的视频：信息块过大。");
        var b = new byte[size];
        s.Position = start;
        s.ReadExactly(b);
        return b;
    }

    static List<Box> ReadChildren(Stream s, long start, long end)
    {
        var list = new List<Box>();
        var h = new byte[16];
        long pos = start;
        while (pos + 8 <= end)
        {
            s.Position = pos;
            s.ReadExactly(h, 0, 8);
            long size = BinaryPrimitives.ReadUInt32BigEndian(h);
            var type = Encoding.ASCII.GetString(h, 4, 4);
            long hs = 8;
            if (size == 1) { s.ReadExactly(h, 8, 8); size = (long)BinaryPrimitives.ReadUInt64BigEndian(h.AsSpan(8)); hs = 16; }
            else if (size == 0) size = end - pos;
            if (size < hs || pos + size > end) break;
            list.Add(new Box { Type = type, Start = pos, HeaderSize = hs, Size = size });
            pos += size;
        }
        return list;
    }

    static Box ReadBoxAt(byte[] b, long pos)
    {
        long size = BE32(b, (int)pos);
        long hs = 8;
        if (size == 1) { size = (long)BE64(b, (int)pos + 8); hs = 16; }
        return new Box { Type = Encoding.ASCII.GetString(b, (int)pos + 4, 4), Start = pos, HeaderSize = hs, Size = size };
    }

    static List<Box> ReadChildren(byte[] b, long start, long end)
    {
        var list = new List<Box>();
        long pos = start;
        end = Math.Min(end, b.Length);
        while (pos + 8 <= end)
        {
            var box = ReadBoxAt(b, pos);
            if (box.Size == 0) box.Size = end - pos;
            if (box.Size < box.HeaderSize || pos + box.Size > end) break;
            list.Add(box);
            pos += box.Size;
        }
        return list;
    }

    /// 按路径找子盒子，例如 Find(b, trak, "mdia", "minf", "stbl")
    static Box? Find(byte[] b, Box parent, params string[] path)
    {
        var cur = parent;
        foreach (var t in path)
        {
            var next = ReadChildren(b, cur.DataStart, cur.End).FirstOrDefault(x => x.Type == t);
            if (next == null) return null;
            cur = next;
        }
        return cur;
    }
}
