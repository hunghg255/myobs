# Xử lý sự cố

## Tự kiểm tra (selftest)

Chạy myobs với `--selftest` để kiểm tra máy này có phát và ghi hình được
không. Không có cửa sổ nào mở ra.

```bash
myobs --selftest
```

Mỗi bước kiểm tra in một dòng:

| Bước | Làm gì |
|---|---|
| ffmpeg | chạy `ffmpeg -version` |
| live volume | tìm bộ lọc `azmq` của ffmpeg |
| hardware encoder | Linux, khi chọn encoder phần cứng: tìm thiết bị VA-API và `h264_vaapi` |
| stream | phát hình mẫu và tiếng thử tới một máy chủ RTMP trên `127.0.0.1`, bằng encoder trong cài đặt |
| recording | ghi chính luồng đó ra file, rồi xoá file |
| certificates | nạp chứng chỉ của hệ thống, cần cho RTMPS |
| settings folder | ghi rồi xoá một file trong thư mục cài đặt |

Mỗi dòng bắt đầu bằng `ok`, `warn` hoặc `FAIL`. Mã thoát là 1 khi có bước
lỗi, ngược lại là 0. Cảnh báo không làm lần chạy thất bại. Mỗi dòng cũng
được ghi vào log.

Trên Windows, myobs là app có cửa sổ, nên console không hiện gì. Hãy đọc
kết quả trong log.

## Log

myobs ghi những gì nó làm và những lỗi gặp phải vào `myobs.log`:

| Hệ điều hành | Thư mục |
|---|---|
| Linux | `~/.local/state/myobs/logs` |
| Windows | `%LOCALAPPDATA%\myobs\Logs` |
| macOS | `~/Library/Logs/myobs` |

- Mỗi dòng bắt đầu bằng thời gian, theo giờ UTC.
- Lỗi của ffmpeg cũng có trong đó, đánh dấu `(ffmpeg)`.
- Khi tới 2 MB, file đổi tên thành `myobs.log.1` và một file mới bắt
  đầu. Chỉ giữ một file cũ.
- Các dòng được ghi bởi một luồng nền. Nếu hơn 256 dòng chờ cùng lúc, các
  dòng mới nhất bị bỏ, và log ghi lại số dòng đã bỏ.

Đính kèm log khi báo lỗi. Log không chứa stream key hay token.
