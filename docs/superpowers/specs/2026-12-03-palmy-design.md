# Palmy — Thiết kế (MVP iOS → v1 → họp/web)

Trạng thái: bản nháp chờ duyệt. Ngày: 2026-12-03.
Quy ước: **[Bạn chọn]** = quyết định của chủ dự án. **[Đề xuất]** = lựa chọn của người viết, cần duyệt.

## 1. Ý định và lý do

Palmy là app iPhone đóng vai "người bạn giữ đồ trong lòng bàn tay". Người dùng ném vào ảnh, hóa đơn, văn bản, giấy tờ. Palmy tự đọc, phân loại, cho tìm lại bằng ngôn ngữ tự nhiên và nhắc đúng lúc.

Vấn đề: thông tin rải rác trong thư viện ảnh, tin nhắn, email. Người dùng quên hạn, khó tìm lại, không có một nơi để "ném vào rồi yên tâm".

Người dùng đầu tiên là chính chủ dự án. Nếu dễ dùng, chi phí tối ưu và chịu được nhiều người dùng thì sẽ bán cho mọi người. Đối tượng mục tiêu: cá nhân bận rộn, hay đi lại, nhiều hóa đơn và giấy tờ. Dân văn phòng cần ghi chú họp là bước mở rộng sau.

## 2. Mục tiêu, phi mục tiêu, phản mục tiêu

**Mục tiêu**
- Capture ít bước nhất có thể, kể cả khi mất mạng.
- Trích xuất đúng các trường quan trọng (loại, số tiền, hạn, nhà cung cấp, ngày giờ, địa điểm) từ tiếng Việt và tiếng Anh.
- Nhắc nhở không bao giờ bị lỡ.
- App đẹp, nhanh, nhẹ, có onboarding tử tế. **[Bạn chọn]**
- Chi phí cho mỗi người dùng thấp. **[Bạn chọn]**

**Phi mục tiêu của MVP** (để dành cho v1 trở đi) **[Bạn chọn]**
- Tài khoản và đồng bộ đa thiết bị.
- Chat hỏi đáp với dữ liệu.
- Chuyển tiếp email, và tự đọc hộp thư.
- Họp, web, Android, tích hợp lịch, chia sẻ gia đình.
- LLM chạy trên máy, kể cả AI sẵn có của Apple. Để nghĩ sau.

**Phản mục tiêu** (thất bại dù chạy đúng kỹ thuật)
- Một lời nhắc bị lỡ.
- Tài liệu của người dùng bị lưu lâu dài ở server mà họ không biết.
- App nặng, chậm, hoặc nhìn như sản phẩm AI làm hàng loạt.
- Chi phí API tăng theo số lượng người dùng mà không kiểm soát được.

## 3. Ràng buộc

- Chỉ iPhone/iOS ở MVP. **[Bạn chọn]**
- Lưu file: local hoặc Cloudflare. Ưu tiên AI trên máy, không thì API rẻ. **[Bạn chọn]**
- Giao diện theo hệ thống skill thiết kế của dự án (`ui-design-core`, `mobile-ui`, `DESIGN.md`). Hướng thẩm mỹ chưa chọn, sẽ làm một vòng mockup sau khi duyệt tài liệu này. **[Bạn chọn]**
- Chữ trên giao diện: viết gốc bằng tiếng Anh, bản dịch tiếng Việt là tính năng bản địa hóa, người dùng chọn trong cài đặt. **[Bạn đồng ý]**
- iOS giới hạn khoảng 64 thông báo cục bộ chờ cùng lúc.

## 4. Các hướng đã cân nhắc

| Hướng | Được | Mất |
|---|---|---|
| **A. Swift/SwiftUI (đã chọn)** | Đẹp, mượt, nhẹ nhất. Vision, Share Extension, thông báo, Widget, App Intents, AI của Apple dùng thẳng. | Chỉ iOS. Android và web là client viết riêng, chỉ dùng chung backend và mô hình dữ liệu. |
| B. React Native/Expo | Một codebase, dễ sang Android và web. | Share Extension, OCR, thông báo nền đều cần module native. App nặng hơn, khó đạt độ mượt native. |
| C. Flutter | Animation đẹp, đa nền tảng. | Cùng vấn đề cầu nối native như B. App lớn nhất. |

Chọn **A** **[Bạn chọn]**, vì ba phần cốt lõi của MVP đều là tích hợp sâu với iOS và bạn ưu tiên đẹp, nhanh, nhẹ.

## 5. Kiến trúc

```
iPhone (SwiftUI)                                 Cloudflare
┌─────────────────────────────────┐              ┌───────────────────────┐
│ Capture (camera/photo/paste/    │              │ Worker: AI proxy      │
│   text/Share Extension)         │              │  - kiểm tra thiết bị  │
│        │                        │   text       │  - giới hạn tần suất  │
│        ▼                        │  (đã che)    │  - gọi model rẻ       │
│ Lưu ngay: Item + Attachment     │ ───────────► │  - không lưu nội dung │
│        │                        │              └──────────┬────────────┘
│        ▼                        │ ◄─────────── JSON trích xuất
│ OCR trên máy (Apple Vision)     │
│        │                        │
│        ▼                        │
│ Hàng đợi AI (offline-safe)      │
│        ▼                        │
│ Kiểm tra → Lưu trường → Gợi ý   │
│ nhắc → Xếp lịch thông báo       │
│ SQLite (+FTS5), file đã mã hóa  │
└─────────────────────────────────┘
```

**Bạn chọn:** native SwiftUI, OCR trên máy, API rẻ chỉ nhận phần chữ, lưu local ở MVP, Cloudflare (R2, Email Workers) cho v1, cùng Postgres cho dữ liệu người dùng (đề xuất, quyết định cuối ở đầu giai đoạn 2).

**Đề xuất:**
- Lưu trữ: SQLite (qua SwiftData hoặc GRDB, builder chọn) với FTS5 để tìm kiếm. File lưu trong thư mục app với Data Protection của iOS.
- Tìm kiếm bằng ngôn ngữ tự nhiên: LLM đổi câu hỏi thành bộ lọc cộng từ khóa, rồi FTS5 truy vấn. Không cần vector DB ở MVP. Khi offline thì tìm từ khóa thường.
- Proxy xác thực thiết bị bằng App Attest cộng token ẩn danh và giới hạn số lần gọi mỗi ngày, vì MVP chưa có tài khoản.
- Cache kết quả theo hash của text, **chỉ lưu trên máy** (không cache ở server, để lời hứa "proxy không lưu nội dung" đúng tuyệt đối).
- Lớp "hiểu nội dung" nằm sau một protocol riêng (`ExtractionProvider`). Sau này thay bằng AI của Apple hoặc model khác không phải viết lại.
- Model API chọn sau khi thử trên khoảng 30 tài liệu tiếng Việt và tiếng Anh thật của bạn (xem giai đoạn 0).

## 6. Mô hình dữ liệu

Mọi bản ghi có `id` (UUID), `createdAt`, `updatedAt`, `deletedAt` (đánh dấu xóa, để đồng bộ sau này) và `deviceId`. **[Đề xuất]** Làm vậy để v1 thêm đồng bộ mà không phải đổi schema.

- **Item**: `source` (camera | photo | paste | text | share | email, email để dành), `kind` (bill | receipt | travel | document | note | photo | other), `title`, `summary`, `rawText`, `language`, `status` (captured | processing | ready | needs_review | failed).
- **Attachment**: `itemId`, `localPath`, `mime`, `byteSize`, `sha256`, `pageIndex`, `thumbnailPath`, `remoteKey` (rỗng cho đến khi có đồng bộ).
- **ExtractedField**: `itemId`, `key` (amount, currency, dueDate, vendor, flightAt, flightTimezone, location...), `value`, `valueType`, `confidence`, `origin` (ai | user). Dạng từng dòng để lọc và tìm theo trường được, và người dùng sửa từng trường được.
- **ExtractionRun**: `itemId`, `model`, `schemaVersion`, `tokensIn`, `tokensOut`, `costEstimate`. Để theo dõi chi phí và độ chính xác.
- **Tag** và **ItemTag**: nhãn tự gắn và nhãn người dùng thêm.
- **Reminder**: `itemId` (có thể rỗng), `title`, `anchorFieldKey` (vd. dueDate), `offset` (vd. −2 ngày) hoặc `fireAt` cố định, `origin` (user | suggested), `state` (suggested | scheduled | fired | done | dismissed), `notificationId`.
- **AIJob**: `itemId`, `type` (extract | parseQuery), `state`, `attempts`, `lastError`. Hàng đợi chịu được mất mạng và thoát app.

## 7. Luồng xử lý

1. **Capture:** tạo Item (`captured`) cùng Attachment, lưu ngay. Người dùng thấy xong trong vài giây, không phụ thuộc mạng.
2. **OCR:** Vision đọc ảnh thành `rawText`. Chữ gõ hoặc dán đi thẳng bước 3.
3. **Che dữ liệu nhạy cảm:** trước khi gửi, che các dãy số dài (số thẻ, số giấy tờ). **[Đề xuất]**
4. **Trích xuất:** AIJob gọi proxy khi có mạng. Model trả JSON theo schema cố định: loại, tiêu đề, tóm tắt, các trường, độ tin cậy.
5. **Kiểm tra:** ngày hợp lý, số tiền đọc được, trường thiếu thì hạ độ tin cậy. Dưới ngưỡng thì Item thành `needs_review` và hỏi người dùng. Không đoán im lặng.
6. **Gợi ý nhắc:** có ngày hạn hay ngày bay thì tạo Reminder `suggested`. Người dùng xác nhận bằng một chạm, vì tự đặt nhắc sai thì mất niềm tin. **[Đề xuất]**
7. **Xếp lịch:** giữ 64 lời nhắc gần nhất làm thông báo cục bộ, xếp lại mỗi lần mở app và khi làm mới nền.

## 8. Nhắc nhở đáng tin cậy

- Thông báo cục bộ là nguồn chính, vì chạy khi offline. Push từ server để v1.
- Bộ xếp lịch luôn giữ cửa sổ 64 lời nhắc gần nhất, tự bù khi có lời nhắc đã bắn hoặc xóa.
- Lời nhắc đã qua giờ mà chưa xử lý hiện trong mục "Đã quá hạn" khi mở app, nên không có lời nhắc nào biến mất. **[Đề xuất]**
- Giờ chuyến bay lưu kèm múi giờ địa phương, không dùng giờ máy.
- Nhắc theo lời nói hoặc gõ ("trước chuyến bay 3 tiếng") được LLM đổi thành `anchorFieldKey` cộng `offset`.

## 9. Quyền riêng tư

**Thứ tự ưu tiên [Bạn chọn]: tiện nghi và độ chính xác trước, quyền riêng tư nâng cao tính sau.** Vì vậy ở MVP:

- OCR trên máy chạy trước. Khi độ tin cậy thấp (đặc biệt với tiếng Việt), app tự động gửi ảnh qua proxy để OCR bằng đám mây, không hỏi từng lần và không có công tắc. **[Bạn chọn b; chạy tự động và không công tắc là đề xuất của tôi]**
- Ảnh gốc luôn được lưu trên máy. Proxy xử lý rồi bỏ ngay, không lưu ảnh hay chữ, không ghi nội dung vào log. Đây là việc rẻ và dễ làm đúng ngay từ đầu, nên giữ.
- Có một dòng thông báo một lần lúc onboarding nói rằng nội dung tài liệu được gửi tới dịch vụ AI để xử lý. App Store có thể yêu cầu sự đồng ý rõ ràng khi chia sẻ dữ liệu cá nhân với AI bên thứ ba, cần đối chiếu quy định mới nhất trước khi nộp app. **[Đề xuất]**
- Giữ nút "Xóa toàn bộ dữ liệu".

**Để sau (v1 trở đi):** công tắc tùy chọn bật/tắt OCR đám mây, che số nhạy cảm trước khi gửi, khóa app bằng Face ID, chế độ "chỉ xử lý trên máy", onboarding giải thích quyền riêng tư chi tiết, chính sách dữ liệu đầy đủ.

Kiến trúc vẫn tách các điểm này ra (proxy là cửa duy nhất đi ra ngoài, lớp OCR nằm sau protocol riêng), để thêm các lớp bảo vệ sau không phải làm lại.

Phần dưới là các mục bảo mật gốc từ bản nháp đầu, nay xếp vào giai đoạn sau trừ những mục đã nói giữ ở trên:

- Ảnh và file gốc không rời máy ở MVP. Chỉ phần chữ (đã che số nhạy cảm) đi qua proxy. *(Thay bằng các điểm ở trên.)*
- Proxy không ghi nội dung vào log và không lưu. Nhà cung cấp model phải có chế độ không dùng dữ liệu để huấn luyện và không giữ lại. **[Đề xuất]**
- File dùng Data Protection của iOS. Khóa app bằng Face ID là tùy chọn trong cài đặt. **[Đề xuất]**
- Có nút "Xóa toàn bộ dữ liệu": xóa DB, file, và hủy mọi thông báo đã xếp.
- Onboarding nói rõ cái gì ở lại trên máy và cái gì được gửi đi.

## 10. Rủi ro và cách giảm

| Rủi ro | Giảm thiểu |
|---|---|
| OCR và AI đọc sai hóa đơn tiếng Việt | Giai đoạn 0 thử trên tài liệu thật trước khi làm tiếp. Hiện độ tin cậy từng trường, cho sửa, và `needs_review` thay vì đoán. |
| Lời nhắc bị lỡ | Thông báo cục bộ, cửa sổ 64, mục "Đã quá hạn", kiểm thử hành vi khi tắt app và đổi múi giờ. |
| Lộ dữ liệu cá nhân | MVP: proxy không lưu và không ghi nội dung vào log, ảnh gốc ở trên máy, một dòng thông báo lúc onboarding, xóa toàn bộ được. Sau đó: công tắc OCR đám mây, che số nhạy cảm, Face ID (v1). Cần kiểm tra yêu cầu của App Store về dữ liệu gửi cho AI bên thứ ba trước khi nộp. |
| Chi phí AI tăng | OCR miễn phí trên máy, model rẻ chỉ nhận chữ, cache theo hash, giới hạn mỗi ngày, theo dõi bằng ExtractionRun. |
| Mất máy là mất dữ liệu (chưa có tài khoản) | iCloud Backup lo tạm. Tài khoản và đồng bộ ở v1. Nói rõ trong onboarding. |
| Proxy bị lạm dụng khi chưa có tài khoản | App Attest, token ẩn danh, giới hạn tần suất. |
| Giao diện trông như hàng AI làm sẵn | Theo `DESIGN.md` và checklist trong skill, một vòng mockup trước khi code. |

## 11. Lộ trình

**Giai đoạn 0 — Kiểm chứng (trước khi build)**
- Thử OCR (Vision) và 2–3 model rẻ trên khoảng 30 tài liệu tiếng Việt và tiếng Anh thật của chủ dự án.
- Đầu ra: bảng độ chính xác cho từng trường, chi phí mỗi tài liệu, model được chọn.
- Một vòng mockup để chọn hướng thẩm mỹ và điền `DESIGN.md`.

**Giai đoạn 1 — MVP (iPhone, một máy, không tài khoản)**
- Capture (camera, ảnh, dán, gõ, Share Extension), OCR, trích xuất, phân loại, tìm kiếm ngôn ngữ tự nhiên, nhắc nhở (gợi ý và theo lời nói), onboarding, tiếng Anh và tiếng Việt, xóa toàn bộ dữ liệu.
- Đầu ra: bản TestFlight dùng được hằng ngày.
- Tiêu chí thành công (**[Đề xuất]**, bạn chỉnh số): dùng hằng ngày trong vài tuần, số tiền và ngày hạn đúng ở hầu hết tài liệu của bạn, không có lời nhắc nào bị lỡ.

**Giai đoạn 2 — v1**
- Tài khoản (Sign in with Apple), đồng bộ qua Postgres (Neon hoặc Supabase, nối từ Worker bằng Hyperdrive) và Cloudflare R2 cho file, sao lưu. Chọn Postgres thay vì D1 vì chat ở v1 cần pgvector. Quyết định cuối ở đầu giai đoạn 2. MVP không cần database người dùng.
- Chat hỏi đáp với dữ liệu.
- Địa chỉ email riêng cho từng người dùng để chuyển tiếp email (Cloudflare Email Workers).
- Push từ server, Widget.
- Đầu ra: sẵn sàng bán công khai.

**Giai đoạn 3 — Họp và web**
- Ghi âm, phiên âm, tóm tắt họp, action item thành nhắc việc.
- Client web, tích hợp lịch, chia sẻ gia đình.
- Cân nhắc Android, và AI sẵn có của Apple cho phần hiểu nội dung.

## 12. Các quyết định bổ sung sau khi người đọc độc lập rà soát **[Đề xuất, cần duyệt]**

- **Câu hỏi tìm kiếm cũng đi qua proxy.** Câu người dùng gõ được gửi đi để đổi thành bộ lọc. Schema bộ lọc không chứa nội dung tài liệu. Chữ trong onboarding nói rõ: nội dung tài liệu và câu bạn hỏi được gửi tới dịch vụ AI để xử lý, và không được lưu lại ở server.
- **iOS tối thiểu: 17.** Vision có hỗ trợ tiếng Việt hay không, và tốt đến đâu, được xác nhận ở giai đoạn 0, chưa giả định.
- **Worker proxy là một sản phẩm giao trong MVP**, nằm trong thư mục `backend/` của repo này. App Attest không chạy trên Simulator, nên bản dev dùng token giả, bản TestFlight dùng App Attest thật.
- **Che dữ liệu nhạy cảm: hoãn sang v1** theo hướng tiện nghi trước. Khi làm, chỉ che dãy từ 12 chữ số trở lên đi kèm từ khóa (thẻ, tài khoản, CCCD/CMND, passport) hoặc qua kiểm tra Luhn, và không che số tiền, số điện thoại, số chuyến bay, ngày. Bước 3 trong luồng xử lý (mục 7) để trống ở MVP, nhưng giữ chỗ trong pipeline.
- **OCR đám mây là tự động và không công tắc ở MVP.** Giai đoạn 0 đo độ chính xác của cả hai đường (trên máy và đám mây) để chọn ngưỡng tin cậy khi chuyển sang đám mây.
- **Nhiều trang và PDF:** một lần quét nhiều trang là một Item với nhiều Attachment. Nhận PDF qua Share Extension và Files. PDF có sẵn chữ thì lấy thẳng, không thì OCR từng trang.
- **Share Extension chỉ lưu vào hộp thư chung (App Group)**, không tự OCR hay gọi AI. App chính xử lý khi mở hoặc ở nền. Cơ sở dữ liệu và hộp thư nằm trong App Group.
- **Giới hạn 64 thông báo:** chấp nhận ở MVP. Giữ 64 lời nhắc gần nhất, xếp lại mỗi lần mở app và khi làm mới nền. Lời nhắc xa hơn cửa sổ chỉ được xếp khi app chạy lại. Với một người dùng thường mở app thì ổn. v1 có push từ server sẽ đóng nốt khe hở này.
- **Giới hạn chi phí:** tối đa 50 tài liệu mỗi ngày mỗi thiết bị, mục tiêu dưới 0,05 USD mỗi người mỗi tháng. Chạm giới hạn thì tài liệu vẫn được lưu và OCR, hàng đợi AI chạy tiếp vào hôm sau.
- **Hàng đợi AI lỗi:** thử lại tối đa 3 lần với thời gian chờ tăng dần, rồi sang `failed`. Có nút "Thử lại" thủ công và trạng thái hiện cho người dùng.
- **Ngưỡng đạt của giai đoạn 0:** số tiền và ngày hạn đúng từ 90% trở lên trên tài liệu in, với tiếng Việt và tiếng Anh tính riêng.

## 13. Để người dựng quyết

- SwiftData hay GRDB cho lưu trữ.
- Chi tiết schema JSON cho trích xuất, ngưỡng độ tin cậy cụ thể.
- Chi tiết onboarding và màn hình, sau vòng mockup.
- Cách đặt tên, cấu trúc module, bộ test.
