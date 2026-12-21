# Phát trực tiếp

## Điểm phát

| Nền tảng | Máy chủ | Lấy key ở đâu |
|---|---|---|
| YouTube | điền sẵn | YouTube Studio → Phát trực tiếp → Luồng |
| Twitch | điền sẵn (RTMPS) | Creator Dashboard → Settings → Stream |
| Kick | điền sẵn (RTMPS) | Dashboard → Settings → Stream URL & Key |
| Instagram, TikTok, X, Facebook | lấy từ nền tảng | trang phát trực tiếp của nền tảng |
| Tuỳ chỉnh | URL `rtmp://` hoặc `rtmps://` bất kỳ | máy chủ của bạn |

Một điểm phát được dùng khi đang bật và có đủ máy chủ lẫn key. Mỗi điểm
phát có thread riêng, nên một nơi chậm không kéo các nơi khác chậm theo.

## Khi một điểm phát rớt mạng

Điểm phát tự kết nối lại khi bật **Auto reconnect** (Settings → Output).
Thời gian chờ tăng từ 1 giây tới 30 giây, tối đa 60 lần thử. Khi kết nối
lại, metadata và sequence header được gửi lại, video tiếp tục từ
keyframe kế tiếp.

## Canvas dọc

Bật **Vertical canvas** trong Settings → Video. Một canvas thứ hai hiện
cạnh canvas chính.

- Mỗi nguồn được co vừa canvas dọc theo bố cục của canvas chính, cho tới
  khi bạn kéo nó trên canvas dọc. Từ đó nó giữ khung và vùng cắt riêng.
- Chọn **Vertical** trong thẻ của điểm phát để gửi canvas dọc tới đó.
- Canvas dọc có bộ mã hoá và bitrate riêng, và chỉ chạy khi có điểm phát
  dùng nó.

## Ghi hình

File ghi chứa đúng các gói của luồng phát canvas chính: không mã hoá lần
hai, không tốn thêm CPU. Có thể vừa phát vừa ghi, hoặc chỉ ghi.
Mặc định là MP4 ghi theo đoạn (máy tắt đột ngột vẫn xem được); FLV chọn
trong Settings → Output.

## Bộ mã hoá

| Tuỳ chọn | Linux | Windows |
|---|---|---|
| H.264 (hardware) | VA-API nếu có, không thì x264 | Media Foundation |
| H.264 (software) | x264 | x264 |

Âm thanh là AAC 48 kHz. Trên Linux, micro và âm thanh hệ thống lấy từ
PulseAudio (hoặc máy chủ Pulse của PipeWire). Trên Windows, micro được
chọn theo tên DirectShow.
