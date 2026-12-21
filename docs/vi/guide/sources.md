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

- Âm thanh của video được trộn vào luồng phát, trừ khi nguồn bị tắt tiếng.
- Nguồn chat vẽ các tin nhắn mới nhất, tin mới ở dưới cùng, trên nền
  trong suốt.
- Nguồn trang web hiện trong preview nhưng chưa có trong luồng phát.
  Xem [tiến độ port](../../PORTING.md).

## Trên canvas

- **Chọn** một nguồn bằng cách bấm vào nó, trên canvas hoặc trong danh sách.
- **Di chuyển** bằng cách kéo. Nguồn tự hít vào cạnh và tâm canvas.
- **Co giãn** bằng tay nắm ở góc dưới bên phải. Tỉ lệ được giữ nguyên.
- **Khoá** nguồn để không bị kéo nhầm; **ẩn** nguồn để bỏ nó khỏi luồng phát.

## Chuyển cảnh

| Kiểu | Hiệu ứng |
|---|---|
| Cut | scene mới hiện ngay |
| Fade | scene cũ mờ dần sang scene mới |
| Fade to black | scene cũ tối dần về đen, rồi từ đen sang scene mới |

Thời lượng từ 150 ms tới 1,5 giây.
