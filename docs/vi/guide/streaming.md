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

## Khi mạng chậm

**Bỏ qua khung khi mạng chậm** (Settings → Output, bật sẵn) giữ một điểm
phát chậm gần với thời gian thực:

- Điểm phát chậm hơn 2 giây sẽ bỏ phần đang xếp hàng.
- Nó phát tiếp từ keyframe kế tiếp. Người xem thấy hình nhảy một chút.
- Các điểm phát khác không bị ảnh hưởng.

Bitrate không đổi: ffmpeg không đổi được bitrate khi đang chạy. Khi tắt
công tắc này, điểm phát có thể chậm tới khoảng 20 giây rồi mới bỏ qua.

## Canvas dọc

Bật **Vertical canvas** trong Settings → Video. Một canvas thứ hai hiện
cạnh canvas chính.

- Mỗi nguồn được co vừa canvas dọc theo bố cục của canvas chính, cho tới
  khi bạn kéo nó trên canvas dọc. Từ đó nó giữ khung và vùng cắt riêng.
- Chọn **Vertical** trong thẻ của điểm phát để gửi canvas dọc tới đó.
- Canvas dọc có bộ mã hoá và bitrate riêng, và chỉ chạy khi có điểm phát
  dùng nó.

## Ghi hình

Có thể vừa phát vừa ghi, hoặc chỉ ghi. Mặc định là MP4 ghi theo đoạn
(máy tắt đột ngột vẫn xem được); FLV chọn trong Settings → Output.

**Chất lượng ghi hình** (Settings → Output) chọn cách ghi:

| Chất lượng | Cách ghi | Chi phí |
|---|---|---|
| Giống luồng phát (mặc định) | giữ nguyên các gói của luồng phát | không tốn thêm CPU |
| Cao | bộ mã hoá thứ hai, mức 18 (CRF của x264) | thêm một lần mã hoá |
| Rất cao | mức 14 | tốn CPU hơn, file lớn hơn |
| Không nén mất | lossless | file rất lớn |

Bộ mã hoá thứ hai nhận khung hình đã ghép và âm thanh đã trộn của luồng
phát. Khi dùng nó, **Codec ghi hình** chọn H.264 hoặc HEVC. HEVC cần
MP4; file FLV luôn là H.264.

- Với **H.264 (hardware)**, nó dùng VA-API (Linux) hoặc Media Foundation
  (Windows) nếu có, không thì x264 hoặc x265.
- Khi máy không theo kịp, file ghi bị bỏ bớt khung hình. Luồng phát
  không bao giờ bị chậm theo.
- Thay đổi chất lượng có hiệu lực từ lần phát hoặc ghi kế tiếp.

## Bộ mã hoá

| Tuỳ chọn | Linux | Windows |
|---|---|---|
| H.264 (hardware) | VA-API nếu có, không thì x264 | Media Foundation |
| H.264 (software) | x264 | x264 |

Âm thanh là AAC 48 kHz. Trên Linux, micro và âm thanh hệ thống lấy từ
PulseAudio (hoặc máy chủ Pulse của PipeWire). Trên Windows, micro được
chọn theo tên DirectShow.

## Đồng hồ âm thanh

Panel **Âm thanh** có một đồng hồ cho micro và một cho âm thanh hệ thống.

- Mỗi đồng hồ hiện mức đỉnh trong 50 ms gần nhất, rồi hạ xuống từ từ.
- Nó đi theo thanh âm lượng và về không khi tắt tiếng.
- Khi đang live, nó hiện đúng thứ đang phát.
- Thang đo từ −60 dB đến 0 dB:

| Màu | Mức đỉnh |
|---|---|
| xanh | dưới −18 dB |
| vàng | −18 dB đến −6 dB |
| đỏ | trên −6 dB |

ffmpeg đo âm thanh. Khi đang live hoặc ghi hình, encoder đo luôn thứ nó
thu. Lúc khác, một ffmpeg nhỏ chạy chỉ để đo, và dừng trước khi lên live
để encoder dùng được thiết bị.

Ngoài lúc live, nguồn đã tắt tiếng hoặc tắt hẳn thì không được thu, nên
đồng hồ để trống.

**QUÁ TẢI** sáng màu đỏ cạnh tên nguồn khi mức đỉnh chạm −0,5 dBFS,
tính trước âm lượng. Nó sáng trong 1,5 giây. Hãy giảm mức ở nguồn: gain
của thiết bị, hoặc app đang phát tiếng.

## Xử lý giọng và bộ giới hạn

| Bước | Áp dụng cho | Tác dụng |
|---|---|---|
| High-pass | micro, khi bật **Xử lý giọng** | cắt tiếng ù dưới 80 Hz |
| Compressor | micro, khi bật **Xử lý giọng** | nén 3:1 trên −20 dBFS, rồi bù +6 dB, để giọng đều |
| Limiter | cả bản trộn, luôn bật | giữ đỉnh ở −1 dBFS, để luồng phát không bao giờ bị vỡ tiếng |

**Xử lý giọng** mặc định tắt. Khi đang live, bật hoặc tắt nó áp dụng
ngay, như âm lượng.

## Âm lượng khi đang live

Âm lượng và tắt tiếng đổi luồng phát và bản ghi ngay, trong lúc live.

| Thay đổi khi live | Khi nào áp dụng |
|---|---|
| Thanh âm lượng | ngay |
| Tắt tiếng, bật tiếng | ngay |
| Xử lý giọng | ngay |
| Bật hoặc tắt một nguồn, chọn micro khác | lần live hoặc ghi hình sau |

Cách hoạt động:

- ffmpeg của encoder nghe lệnh trên một cổng loopback (`127.0.0.1`), qua
  bộ lọc `azmq`.
- myobs gửi âm lượng mới từ một luồng nền. App không bao giờ chờ ffmpeg.
- Khi đang live, nguồn đã tắt tiếng vẫn được thu ở âm lượng 0, để bạn bật
  tiếng lại được.

`azmq` cần ffmpeg build kèm libzmq. Hầu hết bản build đầy đủ đều có. Nếu
ffmpeg của bạn không có, thay đổi âm lượng áp dụng từ lần live hoặc ghi
hình sau, và panel sẽ báo.
