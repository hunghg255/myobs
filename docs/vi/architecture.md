# Kiến trúc

myobs port [Midulive](https://github.com/midudev/midulive) sang Zig 0.17
và [myzig](https://github.com/hunghg255/myzig). Giao diện dùng native UI
của myzig, vẽ bằng GPU. Không liên kết thư viện C nào: thu hình và mã hoá
chạy trong các tiến trình ffmpeg.

## Đường ống phát trực tiếp

| Bước | Chạy ở đâu | File |
|---|---|---|
| Thu hình | mỗi nguồn một ffmpeg, xuất RGBA ra stdout | `src/engine/capture.zig` |
| Trộn khung hình | một thread Zig, chạy theo nhịp fps | `src/engine/pipeline.zig`, `compositor.zig` |
| Mã hoá | mỗi canvas một ffmpeg: nhận RGBA, xuất FLV | `src/engine/ffmpeg.zig` |
| Đọc gói | một thread Zig đọc FLV | `src/engine/flv_reader.zig` |
| Gửi đi | mỗi điểm phát một thread Zig, RTMP hoặc RTMPS | `src/engine/output.zig`, `rtmp.zig` |
| Ghi hình | thread đọc gói: ghi FLV, hoặc MP4 theo đoạn qua `ffmpeg -c copy` | `src/engine/recorder.zig` |

`src/engine/live.zig` khởi động pipeline của một canvas khi Go live hoặc
Record cần đến, và dừng nó khi không còn ai dùng. Sửa scene lúc đang phát
thì pipeline cập nhật theo: nguồn nào vẫn còn thì giữ nguyên tiến trình
thu hình.

## Hiệu năng

| Cách vẽ | Thời gian mỗi khung 1080p |
|---|---|
| Bản tham chiếu, từng pixel | 24 ms |
| Compositor của myobs | 0,8 ms |

Compositor chép nguyên hàng pixel của nguồn đục, tô màu đặc theo từng
hàng, tính sẵn cột khi phóng to thu nhỏ, và bỏ qua các lớp bị một lớp đục
phủ kín khung. Một test ngẫu nhiên kiểm tra mọi đường tắt cho ra đúng
từng pixel như bản tham chiếu. Đo bằng `zig build bench`.

Khung hình được đóng dấu thời gian lúc bộ mã hoá nhận, nên khung đến trễ
sẽ bị bỏ hoặc lặp lại thay vì làm lệch tiếng.

## Kiểm thử

```sh
zig build test     # unit test, test giao diện và test đầu cuối, không mở cửa sổ
zig build lines    # không file nào quá 600 dòng
zig build bench    # đo compositor ở 1080p
```

Test đầu cuối phát qua ffmpeg tới máy chủ RTMP cục bộ, trên cả hai
canvas, và ghi file. Test dùng hình mẫu và âm thanh im lặng, tự bỏ qua
nếu máy không có ffmpeg.
