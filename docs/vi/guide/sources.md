# Scene và nguồn

Một scene là danh sách các nguồn, vẽ từ sau ra trước. Đổi scene trong
panel **Scenes**; khi đang phát, việc đổi scene sẽ chạy hiệu ứng chuyển
cảnh.

## Các loại nguồn

| Nguồn | Linux | Windows | Cần điền |
|---|---|---|---|
| Màn hình | x11grab | gdigrab | không cần |
| Cửa sổ | x11grab, theo id | gdigrab, theo tiêu đề | id X11 (`xwininfo`) hoặc tiêu đề cửa sổ |
| Camera | V4L2 | DirectShow | `/dev/video0`, hoặc tên thiết bị |
| Ảnh | ffmpeg | ffmpeg | đường dẫn file |
| Video | ffmpeg, lặp lại | ffmpeg, lặp lại | đường dẫn file |
| Màu | myobs | myobs | `#RRGGBB` |
| Chữ | ffmpeg drawtext | ffmpeg drawtext | nội dung chữ |
| Đếm ngược | ffmpeg drawtext | ffmpeg drawtext | số phút |
| Chat | myobs | myobs | không cần: lấy chat của panel bên |
| Thông báo | myobs | myobs | không cần: thông báo của Twitch, lấy từ chat |

- Âm thanh của video được trộn vào luồng phát, trừ khi nguồn bị tắt tiếng.
- Nguồn chat vẽ các tin nhắn mới nhất, tin mới ở dưới cùng, trên nền
  trong suốt.
- Nguồn trang web hiện trong preview nhưng chưa có trong luồng phát.
  Xem [tiến độ port](../../PORTING.md).

## Thông báo (alerts)

Nguồn **Thông báo** hiện các thông báo của Twitch dưới dạng một thẻ, từng
cái một, mỗi cái 6 giây, hiện dần lên rồi mờ dần đi. Giữa hai thông báo,
nguồn để trống.

| Thông báo | Sự kiện Twitch |
|---|---|
| Ada vừa đăng ký! | đăng ký mới |
| Ada đã đăng ký 7 tháng! | gia hạn đăng ký, kèm số tháng |
| Bo tặng một lượt đăng ký cho Cy! | tặng một lượt đăng ký |
| Bo tặng 5 lượt đăng ký! | tặng hàng loạt, hiện một lần chứ không phải mỗi lượt một lần |
| Dee đang raid cùng 42 người xem! | raid |
| Eve đã cheer 100 bits! | cheer |

- Thông báo lấy từ chat Twitch, nên chat phải đang kết nối (tab **Chat**
  của panel bên). Đọc ẩn danh là đủ.
- Thông báo chờ trong một hàng đợi 32 cái. Cái nào tới khi đang có cái
  khác hiện thì chờ tới lượt.
- Lượt follow không có thông báo: Twitch không gửi follow qua chat.
- Nút chuông ở dòng của nguồn gửi một thông báo thử, lần lượt từng loại.

## Trên canvas

- **Chọn** một nguồn bằng cách bấm vào nó, trên canvas hoặc trong danh sách.
- **Di chuyển** bằng cách kéo. Nguồn tự hít vào cạnh và tâm canvas.
- **Co giãn** bằng tay nắm ở góc dưới bên phải. Tỉ lệ được giữ nguyên.
- **Cắt (crop)** bằng các thanh trắng ở giữa mỗi cạnh. Kéo một thanh vào
  trong để cắt cạnh đó; khung thu nhỏ theo. Một pixel canvas cắt một
  pixel của nguồn, đúng chính xác khi nguồn hiện ở kích thước gốc.
- **Khoá** nguồn để không bị kéo nhầm; **ẩn** nguồn để bỏ nó khỏi luồng phát.

## Hoàn tác và làm lại

Hai mũi tên trên thanh tiêu đề, hoặc phím tắt bên dưới, hoàn tác và làm
lại các thay đổi trên scene: thêm, di chuyển, co giãn, cắt, xoá nguồn, và
thêm, đổi tên, chuyển scene.

- Một lần kéo là một bước, dù kéo lâu bao nhiêu.
- Giữ tối đa 100 bước, tới khi tắt app.
- Cài đặt, âm thanh và tài khoản không bị hoàn tác.

## Phím tắt

Ctrl là Command trên macOS. Phím tắt tắt khi đang mở hộp thoại hoặc cài
đặt. Khi một ô nhập chữ đang nhận bàn phím, Delete và các phím mũi tên
sửa chữ trong ô đó.

| Phím | Tác dụng |
|---|---|
| Ctrl+Z | hoàn tác |
| Ctrl+Shift+Z, Ctrl+Y | làm lại |
| Delete, Backspace | xoá nguồn đang chọn |
| Ctrl+D | nhân đôi nguồn đang chọn |
| Ctrl+] / Ctrl+[ | đưa lên trên / đưa xuống dưới |
| Mũi tên | dịch 1 pixel |
| Shift+mũi tên | dịch 10 pixel |
| Ctrl+L | khoá hoặc mở khoá |
| Ctrl+Shift+H | ẩn hoặc hiện |
| Escape | bỏ chọn |
| Ctrl+1 tới Ctrl+9 | chuyển sang scene 1 tới 9 |
| Ctrl+, | mở cài đặt |
| Ctrl+Shift+R | bắt đầu hoặc dừng ghi hình |

Phím mũi tên di chuyển nguồn trên canvas ngang.

## Chuyển cảnh

| Kiểu | Hiệu ứng |
|---|---|
| Cut | scene mới hiện ngay |
| Fade | scene cũ mờ dần sang scene mới |
| Fade to black | scene cũ tối dần về đen, rồi từ đen sang scene mới |

Thời lượng từ 150 ms tới 1,5 giây.
