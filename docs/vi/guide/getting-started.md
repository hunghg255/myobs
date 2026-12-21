# Bắt đầu

Hiện myobs chạy được trên Linux và Windows. Trên macOS, app build được và
mở được cửa sổ, nhưng phần thu hình và mã hoá chưa được port.

## Cần chuẩn bị

| | Linux | Windows |
|---|---|---|
| Zig | 0.17.0 | 0.17.0 |
| ffmpeg | `sudo apt install ffmpeg` | `winget install ffmpeg` |
| Lúc chạy | GTK 3, X11 (hoặc XWayland) | Windows 10 trở lên |

ffmpeg phải có trong `PATH`. Muốn dùng bản ffmpeg khác thì đặt biến
`MYOBS_FFMPEG`.

## Build và chạy

```sh
git clone --recursive https://github.com/hunghg255/myobs
cd myobs
zig build run -Doptimize=ReleaseFast
```

Build bản Windows từ máy nào cũng được:

```sh
zig build -Dtarget=x86_64-windows-gnu -Doptimize=ReleaseSmall
```

Thanh trạng thái hiện **Encoder ready (ffmpeg)** màu xanh khi myobs tìm
thấy ffmpeg. Nếu hiện **No encoder**, hãy cài ffmpeg rồi mở lại myobs.

## Buổi phát đầu tiên

1. Trong **Destinations**, chọn **Add destination** rồi chọn nền tảng.
   Địa chỉ máy chủ được điền sẵn.
2. Dán stream key. Dòng gợi ý bên dưới cho biết nền tảng để key ở đâu.
3. Bấm **Go live**. Mỗi điểm phát hiện trạng thái: đang kết nối, đang
   phát hoặc đang kết nối lại.

## Lần ghi hình đầu tiên

Bấm **Record**. File nằm trong `~/Videos` (`%USERPROFILE%\Videos` trên
Windows), hoặc thư mục đặt trong **Settings → Output**. Tên file có dạng
`myobs-<ngày>_<giờ>.mp4`. File MP4 ghi theo từng đoạn (fragmented), nên
máy tắt đột ngột thì file vẫn xem được. Settings → Output có thêm lựa
chọn FLV.

## Chạy thử không cần thiết bị

Trên máy không có màn hình, camera hay micro, myobs dùng hình mẫu và âm
thanh im lặng thay thế:

```sh
MYOBS_FAKE_CAPTURE=1 zig-out/bin/myobs
```

Chạy headless, không mở cửa sổ, cũng được:

```sh
MYOBS_FAKE_CAPTURE=1 zig-out/bin/myobs --myzig-snapshot=/tmp/rec.png \
  --myzig-script="click:Record;live:4;click:Stop recording;live:1"
```

## Chuyển từ OBS Studio sang

**Settings → General → Import scenes** thêm các scene trong bộ scene
đang dùng của OBS, giữ vị trí, tỉ lệ, khung và vùng cắt như bên OBS, co
cho vừa canvas của myobs. myobs tìm cấu hình OBS ở `~/.config/obs-studio`
(Linux) hoặc `%APPDATA%\obs-studio` (Windows).

| Nguồn trong OBS | Nguồn trong myobs |
|---|---|
| Screen Capture (XSHM, PipeWire), Display Capture | Màn hình |
| Window Capture (Xcomposite, PipeWire, Windows) | Cửa sổ |
| Video Capture Device (V4L2, DirectShow) | Camera |
| Image, Media Source | Ảnh, Video |
| Color Source, Text (FreeType 2, GDI+) | Màu, Chữ |
| Browser | Trang web |

Bộ lọc, scene lồng nhau và nguồn từ plugin sẽ bị bỏ qua; thông báo sẽ
cho biết bỏ qua bao nhiêu nguồn.
