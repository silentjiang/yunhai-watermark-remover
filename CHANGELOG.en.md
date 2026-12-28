# Changelog

English | [简体中文](CHANGELOG.md)

For earlier versions, see [GitHub Releases](https://github.com/silentjiang/yunhai-watermark-remover/releases).

## [1.5.1] - 2026-12-28

1.5.0 was not released separately, so its changes are included here.

### Added

- X (Twitter) downloads: paste a post link (`x.com/…/status/<number>`). No login needed.
  - Videos are downloaded as the original mp4 file (H.264), up to 4K in our tests.
  - Images are downloaded at original size. Posts with several images, or with both images and videos, support 「下载全部」 (Download all) and 「选择下载…」 (Choose).
  - Posts marked as sensitive and posts from protected accounts require login and are not supported.
- Instagram downloads: posts, Reels and `instagram.com/share/…` short links. No login needed.
  - Videos are downloaded in the H.264 version, which plays everywhere (720p in our tests). Instagram's higher qualities are usually VP9, which may not open in Photos or QuickTime on a Mac, so they are not used.
  - Images are downloaded at original size. Multi-image posts support 「下载全部」 (Download all) and 「选择下载…」 (Choose); videos in them are saved as mp4 files with the same numbering.
  - Stories and private accounts require login and are not supported. If you open too many links without logging in, Instagram may limit access for a while; try again later.
  - Parsing an Instagram link takes about 20 seconds.
- Kuaishou video downloads (1.5.0): `kuaishou.com/f/…` share links and video page links. No login needed.
  - 「最高画质」 (Highest quality) downloads the best available version (up to 1080p HEVC in our tests).
  - 「优先 H.264」 (Prefer H.264) downloads the H.264 version (720p in our tests) for better compatibility.
  - 「仅下载音频」 (Audio only) and 「音视频同时下载」 (Video + audio) also work. Kuaishou photo albums are not supported yet.

### Other

- The window title shows "云海去水印 v1.5.1".
