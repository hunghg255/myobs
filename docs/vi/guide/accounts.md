# Twitch, YouTube và chat

Đăng nhập Twitch và YouTube trong **Cài đặt → Tài khoản**. Sau đó myobs có thể:

- đưa stream key vào một điểm phát;
- đặt tiêu đề và danh mục trên Twitch;
- hiện chat của cả hai trong một panel và gửi tin tới cả hai.

<div class="screenshot">

![Cài đặt, Tài khoản: thẻ Twitch, YouTube và tùy chọn chat](../../images/accounts.png)

</div>

## Client ID

Mỗi nền tảng cần một app của riêng bạn. myobs không kèm client ID nào.

| Nền tảng | Ở đâu | Nhập gì |
|---|---|---|
| Twitch | [dev.twitch.tv](https://dev.twitch.tv/console/apps), loại client **Public** | Client ID |
| YouTube | Google Cloud, YouTube Data API v3, OAuth client loại **Desktop app** | Client ID và client secret |

Bạn cũng có thể đặt chúng bằng biến môi trường:

| Biến | Cho |
|---|---|
| `MYOBS_TWITCH_CLIENT_ID` | Twitch |
| `MYOBS_YOUTUBE_CLIENT_ID` | YouTube |
| `MYOBS_YOUTUBE_CLIENT_SECRET` | YouTube |

Ô trong Cài đặt được ưu tiên hơn biến môi trường. Secret của Google cho app
desktop không phải bí mật, nên có thể lưu trong profile.

## Đăng nhập

| Nền tảng | Cách |
|---|---|
| Twitch | Mã thiết bị. myobs hiện một mã và mở twitch.tv/activate. Chấp nhận ở đó. |
| YouTube | PKCE. myobs mở trang của Google. Google đưa trình duyệt về một server tạm trên `127.0.0.1`. |

Token được lưu trong `accounts.json` cạnh profile. Trên Linux và macOS chỉ
bạn đọc được tệp này. Token hết hạn được tự làm mới.

## Stream key, tiêu đề và danh mục

- **Dùng stream key của tôi** đưa key vào điểm phát Twitch hoặc YouTube đầu
  tiên. Nếu chưa có, myobs thêm một đích.
- Với Twitch, **Tải** đọc tiêu đề và danh mục. **Lưu** ghi chúng lại. Danh
  mục được tìm theo tên.

## Chat

Mở tab **Chat** ở panel bên phải.

<div class="screenshot">

![Tab chat: trạng thái Twitch và YouTube, tin nhắn và ô soạn](../../images/chat.png)

</div>

- **Kết nối chat** kết nối mọi chat có thể bắt đầu.
- Chat cũng tự kết nối khi lên live, trừ khi bạn tắt tùy chọn này.
- Twitch: kênh trong Cài đặt, hoặc kênh của bạn. Chưa đăng nhập thì chỉ đọc.
- YouTube: myobs chờ một buổi live, rồi đọc chat của nó.
- Tin bạn gửi tới mọi chat đã kết nối nhận được.
- Super Chat hiện kèm số tiền.
- Emote Twitch và emoji riêng của YouTube được vẽ ngay trong chữ. Ảnh chưa
  tải xong thì hiện tên.
- Badge đứng trước tên. Khi đã đăng nhập Twitch, badge là ảnh của kênh.
  Nếu không, mỗi loại có một biểu tượng:

| Biểu tượng | Badge |
|---|---|
| máy quay đỏ | chủ kênh |
| kiếm xanh lá | mod |
| đá quý hồng | VIP |
| sao tím | người đăng ký (sub) |
| sao xanh lá | hội viên YouTube |
| dấu tích | đã xác minh hoặc partner |

Ảnh là PNG, tải một lần và giữ trong phiên (tối đa 512 ảnh). Emote động
hiện dạng tĩnh.

| Chấm | Nghĩa |
|---|---|
| xám | tắt |
| vàng | đang kết nối |
| xanh | đã kết nối |
| đỏ | lỗi: đăng nhập lại |

## Kiểm duyệt

Gõ `/` trong ô soạn để xem các lệnh. Nhấn **Tab** hoặc bấm vào một lệnh để
điền nó. Lệnh chỉ dùng cho Twitch. Lệnh cần chat đã kết nối và đã đăng
nhập Twitch.

- Bạn thao tác với tư cách người đã đăng nhập, trên kênh đang đọc chat. Vì
  vậy mod của kênh khác cũng dùng được ở kênh đó.
- Raid, VIP, mod, marker và quảng cáo chỉ dùng được trên kênh của bạn.
- Chat báo việc đã làm, hoặc lý do Twitch từ chối, bằng chữ đỏ.

| Lệnh | Tác dụng |
|---|---|
| `/me <message>` | Gửi tin nhắn dạng hành động |
| `/announce <message>` | Đăng thông báo nổi bật |
| `/ban <user> [reason]`, `/unban <user>` | Cấm hoặc bỏ cấm |
| `/timeout <user> [seconds] [reason]`, `/untimeout <user>` | Tạm cấm (mặc định 600 giây), hoặc bỏ tạm cấm |
| `/clear` | Xóa chat cho mọi người |
| `/slow [seconds]`, `/slowoff` | Chế độ chậm (mặc định 30 giây, từ 3 đến 120) |
| `/followers [minutes]`, `/followersoff` | Chỉ người theo dõi |
| `/subscribers`, `/subscribersoff` | Chỉ người đăng ký |
| `/emoteonly`, `/emoteonlyoff` | Chỉ emote |
| `/uniquechat`, `/uniquechatoff` | Chặn tin nhắn lặp lại |
| `/shoutout <channel>` | Giới thiệu một kênh |
| `/raid <channel>`, `/unraid` | Bắt đầu hoặc hủy raid |
| `/mod <user>`, `/unmod <user>` | Cho hoặc bỏ quyền mod |
| `/vip <user>`, `/unvip <user>` | Cho hoặc bỏ VIP |
| `/marker [description]` | Đánh dấu thời điểm này của buổi live |
| `/commercial [30-180]` | Chạy quảng cáo |

Chuột phải vào một tin Twitch để có **Xóa tin nhắn**, **Tạm cấm 10 phút**
và **Cấm**. Khi mod xóa tin, do cấm, tạm cấm, `/clear` hay xóa từng tin,
tin đó hiện là *Tin nhắn đã bị xóa*.

Các lệnh này cần nhiều quyền Twitch hơn lúc đăng nhập trước đây. Nếu bạn
đã đăng nhập từ trước, chat sẽ nhắc bạn đăng xuất rồi đăng nhập lại trong
**Cài đặt → Tài khoản**.
