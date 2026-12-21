# Cập nhật

myobs kiểm tra bản phát hành mới nhất trên GitHub, tải bản mới, kiểm tra
rồi cài. Bản mới chạy từ lần mở myobs kế tiếp.

## Kiểm tra

- **Kiểm tra cập nhật** (Settings → General) kiểm tra ngay sau khi mở app,
  sau đó mỗi ngày một lần.
- **Kiểm tra ngay**, cạnh công tắc đó, kiểm tra luôn và mở hộp thoại cập
  nhật.
- Bản mới tìm thấy khi kiểm tra nền nằm chờ trên thanh trạng thái, dạng
  **Cập nhật 0.2.0**. Không có gì bật lên khi bạn đang phát.
- **Bỏ qua bản này**: các lần kiểm tra nền không đề xuất bản đó nữa.

## Cài đặt

1. **Cài đặt** tải file thực thi mới.
2. myobs kiểm tra SHA-256 và chữ ký Ed25519 của file.
3. myobs đặt file mới vào chỗ file đang chạy.
4. **Khởi động lại** mở bản mới. Khi đang phát hoặc ghi hình, nút này chờ
   tới khi bạn dừng.

File không qua kiểm tra bị xoá, và hộp thoại nói lý do:

| Thông báo | Ý nghĩa |
|---|---|
| `ChecksumMismatch` | file tải về không phải file manifest ghi |
| `BadSignature` | manifest không được ký bằng khoá của myobs |
| `Unsigned` | manifest không có chữ ký |
| `HttpStatus` | GitHub hoặc mạng trả về lỗi |

Trên Windows, `myobs.exe` đang chạy được đổi tên thành `myobs.exe.old`,
và lần mở kế tiếp sẽ xoá nó.

## Bản build không có khoá

Bản build có `src/update.pub` rỗng không tự cài gì. Nó vẫn báo có bản mới,
và **Mở trang phát hành** mở trang đó trên GitHub.

Chữ ký, chứ không phải GitHub, quyết định cái gì được cài: ai đó đăng được
bản phát hành mà không có khoá thì cũng không làm myobs cài được nó.

## Đăng bản phát hành

Tạo cặp khoá một lần:

```bash
zig build release -- keygen ~/myobs-keys
```

- Đặt khoá công khai được in ra vào `src/update.pub` rồi commit.
- Không đưa `update.key` vào repository. Lưu nó làm secret
  `MYOBS_UPDATE_KEY` của repository trên GitHub.

Mỗi lần phát hành:

1. Đặt phiên bản trong `src/app.zig` và `build.zig.zon`.
2. Thêm mục `## <phiên bản>` vào `CHANGELOG.md`: đó là ghi chú phát hành.
3. Đẩy tag `v<phiên bản>`.

Workflow `release` build Linux x86_64 và Windows (64-bit và 32-bit), ký
rồi đăng bản phát hành. Manifest được tải lên sau cùng.

Ký thủ công:

```bash
zig build release -- sign --version 0.2.0 --out dist \
  linux-x86_64=zig-out/bin/myobs
```

`--base-url` dùng máy chủ riêng để phục vụ file thực thi.
`MYOBS_UPDATE_URL` cho một bản build đọc manifest khác, để thử nghiệm.
