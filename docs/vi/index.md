---
layout: home

hero:
  name: myobs
  text: Phát trực tiếp lên mọi nơi cùng lúc
  tagline: Studio livestream viết bằng Zig. Một luồng phát gửi tới YouTube, Twitch, Kick, TikTok và mọi máy chủ RTMP, khung ngang và khung dọc cùng lúc. Khoảng 2 MB, chạy trên Linux và Windows.
  image:
    src: /logo.svg
    alt: Logo myobs
  actions:
    - theme: brand
      text: Bắt đầu
      link: /vi/guide/getting-started
    - theme: alt
      text: Cách hoạt động
      link: /vi/architecture
    - theme: alt
      text: GitHub
      link: https://github.com/hunghg255/myobs

features:
  - icon: 📡
    title: Phát nhiều nơi
    details: Mã hoá một lần, mỗi điểm phát có thread riêng. Điểm phát nào rớt mạng sẽ tự kết nối lại, thời gian chờ tăng dần.
    link: /vi/guide/streaming
  - icon: 📱
    title: Khung ngang và khung dọc
    details: Canvas 9:16 thứ hai, có bố cục và bitrate riêng, cho TikTok, Instagram và Shorts, phát cùng lúc với canvas 16:9.
    link: /vi/guide/streaming
  - icon: 🎬
    title: Scene, nguồn, chuyển cảnh
    details: Màn hình, cửa sổ, camera, ảnh, video, màu, chữ và đồng hồ đếm ngược. Kéo, co giãn và hít cạnh trên canvas; chuyển cảnh mờ dần.
    link: /vi/guide/sources
  - icon: ⚡
    title: Nhẹ từ thiết kế
    details: Trộn một khung 1080p mất dưới 1 ms trên CPU. Không có gì thay đổi thì không vẽ lại, và app chỉ là một file nhỏ.
    link: /vi/architecture
  - icon: 🎨
    title: Sáu bộ màu, ba độ đậm icon
    details: Studio, Ocean, Ember, Forest, Graphite và Daylight, bộ nào cũng được kiểm tra độ tương phản. Đổi ngay trong Settings.
    link: /vi/guide/appearance
  - icon: 🧪
    title: Kiểm thử đầu cuối
    details: Test phát qua ffmpeg tới máy chủ RTMP cục bộ và ghi file, dùng hình mẫu thay cho thiết bị. Không mở cửa sổ nào.
    link: /vi/architecture
---

<div class="screenshot">

![myobs: canvas, scene, nguồn, âm thanh, chuyển cảnh và điểm phát](../images/main.png)

</div>
