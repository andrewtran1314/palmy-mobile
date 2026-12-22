/// Public Terms of Use and Privacy Policy, served by the Worker until Palmy
/// has its own domain: GET /terms and GET /privacy (?lang=vi|en, else
/// Accept-Language). Keep these in step with docs/policy/free-plan.md and
/// with what the app and Worker actually do with data.

export const LEGAL_UPDATED = "2026-12-16";
const PRIVACY_UPDATED = "2026-12-20";

type Lang = "en" | "vi";
type Doc = "terms" | "privacy";

export function legalContent(doc: Doc, lang: Lang) {
  const { updated, contact } = TEXT[lang];
  return { ...TEXT[lang][doc], updated, contact, updatedAt: doc === "privacy" ? PRIVACY_UPDATED : LEGAL_UPDATED };
}

export function legalLang(request: Request): Lang {
  const q = new URL(request.url).searchParams.get("lang");
  if (q === "vi" || q === "en") return q;
  const accept = (request.headers.get("Accept-Language") ?? "").toLowerCase();
  return accept.startsWith("vi") ? "vi" : "en";
}

export function legalPage(doc: Doc, lang: Lang, supportEmail?: string): Response {
  const t = legalContent(doc, lang);
  const contact = supportEmail
    ? `<p>${TEXT[lang].contact} <a href="mailto:${supportEmail}">${supportEmail}</a>.</p>`
    : "";
  const other = lang === "vi" ? "en" : "vi";
  const html = `<!doctype html>
<html lang="${lang}"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${t.title} — Palmy</title>
<style>
:root{color-scheme:light dark}
body{font:16px/1.6 -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif;max-width:680px;margin:0 auto;padding:32px 20px 64px;color:#1d1b16;background:#faf8f3}
@media (prefers-color-scheme:dark){body{color:#f1eee6;background:#141310}a{color:#f5b301}}
h1{font-size:28px;margin:0 0 4px}h2{font-size:18px;margin:28px 0 8px}
.meta{color:#8a8578;font-size:14px;margin-bottom:24px}ul{padding-left:20px}a{color:#b07d00}
</style></head><body>
<h1>${t.title}</h1>
<p class="meta">${t.updated} ${t.updatedAt} · <a href="?lang=${other}">${TEXT[lang].switchLang}</a></p>
${t.body}
${contact}
</body></html>`;
  return new Response(html, {
    headers: {
      "content-type": "text/html; charset=utf-8",
      "cache-control": "public, max-age=3600",
    },
  });
}

const TEXT: Record<Lang, {
  updated: string; switchLang: string; contact: string;
  terms: { title: string; body: string };
  privacy: { title: string; body: string };
}> = {
  en: {
    updated: "Last updated",
    switchLang: "Tiếng Việt",
    contact: "Questions? Contact us at",
    privacy: {
      title: "Privacy Policy",
      body: `
<p>Palmy helps you capture notes, receipts, bills, documents, reminders and meetings, and find them again. This policy explains what data Palmy handles, why, and the choices you have.</p>

<h2>What we collect</h2>
<ul>
<li><b>Account details:</b> your email address, your name if you provide it, and an account identifier from Sign in with Apple or Google when you use them. We use an email delivery provider to send sign-in codes. Codes expire after 10 minutes; we store a protected hash, not the code itself. Existing passwords are stored only as salted hashes.</li>
<li><b>Content you save:</b> notes, photos, PDFs, receipts, bills, reminders, subscriptions, meeting transcripts and summaries, plus the details Palmy extracts from them. When you are signed in, this content is synced to Palmy's cloud so it is available on your devices.</li>
<li><b>Usage and limits:</b> a random device token, your time zone and counts of AI and voice use, so we can apply plan limits. Your IP address is used briefly to prevent abuse and is not stored with your content.</li>
<li><b>Purchases:</b> if you subscribe, we receive your subscription status from Apple through a subscription management provider. We never receive your payment card details.</li>
</ul>

<h2>Voice and meetings</h2>
<p>Palmy can transcribe speech on your device, including with an optional download for offline transcription. For online transcription, Palmy may send audio to third-party speech processing services. To correct transcription errors, Palmy may send the transcript, not the audio, to an AI provider.</p>
<p>Meeting audio is saved on your device. If live transcription is unavailable, Palmy can finish on your device with the offline download or send the audio to a speech processing service when a connection is available. The local recording is available for re-transcription for up to seven days after transcription. Palmy does not back up or sync meeting audio, and does not store it on its servers.</p>

<h2>How AI is used</h2>
<p>Palmy may send relevant text or images to third-party AI providers to read, summarize, tag or search your saved content, or to answer questions about it. These providers process the content only to return the result to you. We do not sell your data or use it for advertising.</p>

<h2>Photo location</h2>
<p>Palmy does not ask for your current location. If you choose to save a photo’s location, Palmy uses GPS already embedded in the image. Coordinates may be sent to a mapping service to look up the address. Saved places sync with the item, and relevant addresses may be sent to an AI provider when you ask about where a photo was taken. You can remove the saved location without deleting the photo.</p>

<h2>Where data is stored and for how long</h2>
<ul>
<li>We use a third-party cloud hosting provider to store and sync your content across devices.</li>
<li><b>Free plan:</b> cloud copies of files (photos, PDFs and their thumbnails) are deleted 7 days after upload. The item itself — text, summary and details — stays and keeps syncing. Files on your device are not affected.</li>
<li><b>Pro:</b> cloud files are kept while your subscription is active. If it ends, files older than 7 days are deleted after a 7-day grace period.</li>
<li>Items you delete are removed; a deletion marker is kept for up to 30 days so your other devices can sync the deletion.</li>
<li>Data on your device stays there until you delete it. Each account's data on a device is kept separate and is never shown to another account.</li>
</ul>

<h2>What we don't do</h2>
<p>Palmy has no advertising, does not track you across other apps or websites, and does not use third-party analytics.</p>

<h2>Your choices</h2>
<ul>
<li><b>Sign out</b> at any time; your data stays on the device but stops syncing.</li>
<li><b>Delete your account</b> in the app (Account › Delete account). Palmy deletes your account and cloud content. To prevent a quota reset if you rejoin, we retain only pseudonymous identifiers and the current week’s usage counts until that week rolls over. This record contains no email address or content.</li>
<li><b>Delete everything on this phone</b> in Settings removes your local items, files and scheduled notifications.</li>
<li>You can turn off notifications, microphone and speech recognition access in iOS Settings.</li>
</ul>

<h2>Children</h2>
<p>Palmy is not directed to children under 13 and we do not knowingly collect their data.</p>

<h2>Changes</h2>
<p>We will update this page when our practices change and revise the date above.</p>`,
    },
    terms: {
      title: "Terms of Use",
      body: `
<p>By creating an account or using Palmy you agree to these terms.</p>

<h2>Your account</h2>
<p>You need an account to use Palmy. Keep your sign-in details safe; you are responsible for activity under your account. You can delete your account at any time in the app.</p>

<h2>Your content</h2>
<p>You keep ownership of everything you save in Palmy. You give us permission to store, sync and process it only to provide the service to you — for example to read documents, transcribe speech, summarize meetings and search your items.</p>

<h2>Acceptable use</h2>
<p>Don't use Palmy to break the law, to store content you have no right to, or to attack, overload or reverse-engineer the service. We may suspend accounts that do.</p>

<h2>AI results</h2>
<p>Summaries, extracted amounts and dates, answers and transcripts are generated automatically and can be wrong or incomplete. Check anything important — such as amounts, due dates and decisions — against the original. Palmy does not give financial, legal or medical advice.</p>

<h2>Plans and subscriptions</h2>
<ul>
<li>The Free plan includes weekly AI and voice limits and keeps cloud copies of files for 7 days after upload.</li>
<li>Palmy Pro is an auto-renewing subscription purchased through Apple. Payment is charged to your Apple Account, it renews unless cancelled at least 24 hours before the end of the period, and you can manage or cancel it in your Apple Account settings. Refunds are handled by Apple.</li>
<li>Limits and features may change; we will tell you in the app before a change reduces what your plan includes.</li>
</ul>

<h2>Availability</h2>
<p>We work to keep Palmy reliable but can't promise it will always be available or error-free. Keep copies of anything critical.</p>

<h2>Liability</h2>
<p>Palmy is provided "as is". To the extent permitted by law, we are not liable for indirect or consequential losses, or for loss of data, arising from your use of the service.</p>

<h2>Changes and termination</h2>
<p>We may update these terms; continued use after an update means you accept it. You can stop using Palmy and delete your account at any time.</p>`,
    },
  },
  vi: {
    updated: "Cập nhật lần cuối",
    switchLang: "English",
    contact: "Có câu hỏi? Liên hệ chúng tôi qua",
    privacy: {
      title: "Chính sách quyền riêng tư",
      body: `
<p>Palmy giúp bạn lưu ghi chú, hóa đơn, biên lai, tài liệu, lời nhắc và cuộc họp, rồi tìm lại nhanh chóng. Chính sách này giải thích Palmy xử lý dữ liệu gì, vì sao, và bạn có những lựa chọn nào.</p>

<h2>Dữ liệu chúng tôi thu thập</h2>
<ul>
<li><b>Thông tin tài khoản:</b> email, tên (nếu bạn cung cấp) và mã định danh tài khoản từ Đăng nhập với Apple hoặc Google khi bạn dùng. Chúng tôi dùng dịch vụ gửi email để gửi mã đăng nhập. Mã hết hạn sau 10 phút; Palmy lưu mã băm được bảo vệ, không lưu mã gốc. Mật khẩu đã có chỉ được lưu dưới dạng mã băm có muối.</li>
<li><b>Nội dung bạn lưu:</b> ghi chú, ảnh, PDF, biên lai, hóa đơn, lời nhắc, gói đăng ký, bản ghi và tóm tắt cuộc họp, cùng các thông tin Palmy trích xuất từ đó. Khi bạn đăng nhập, nội dung này được đồng bộ lên đám mây của Palmy để dùng trên các thiết bị của bạn.</li>
<li><b>Mức sử dụng và giới hạn:</b> một mã thiết bị ngẫu nhiên, múi giờ và số lần dùng AI/giọng nói để áp dụng giới hạn của gói. Địa chỉ IP chỉ được dùng tạm thời để chống lạm dụng và không lưu cùng nội dung của bạn.</li>
<li><b>Mua hàng:</b> nếu bạn đăng ký, chúng tôi nhận thông tin về trạng thái gói từ Apple qua một nhà cung cấp dịch vụ quản lý gói đăng ký. Chúng tôi không bao giờ nhận thông tin thẻ thanh toán của bạn.</li>
</ul>

<h2>Giọng nói và cuộc họp</h2>
<p>Palmy có thể chép lời ngay trên thiết bị, kể cả khi không có mạng nếu bạn tải thêm dữ liệu nhận dạng giọng nói. Khi chép lời trực tuyến, Palmy có thể gửi âm thanh tới dịch vụ xử lý giọng nói của bên thứ ba. Để sửa lỗi chép lời, Palmy có thể gửi bản chép lời, chứ không gửi âm thanh, tới nhà cung cấp dịch vụ AI.</p>
<p>Âm thanh cuộc họp được lưu trên thiết bị của bạn. Nếu không thể chép lời trực tiếp, Palmy có thể hoàn tất ngay trên thiết bị bằng dữ liệu đã tải hoặc gửi âm thanh đến dịch vụ xử lý giọng nói khi có kết nối mạng. Bản ghi trên thiết bị có thể dùng để chép lời lại trong tối đa bảy ngày kể từ lần chép lời đầu tiên. Palmy không sao lưu, đồng bộ hoặc lưu âm thanh cuộc họp trên máy chủ của mình.</p>

<h2>Cách AI được sử dụng</h2>
<p>Palmy có thể gửi văn bản hoặc hình ảnh liên quan tới các nhà cung cấp dịch vụ AI bên thứ ba để đọc, tóm tắt, gắn nhãn, tìm kiếm nội dung đã lưu hoặc trả lời câu hỏi về nội dung đó. Các nhà cung cấp chỉ xử lý nội dung để trả kết quả cho bạn. Chúng tôi không bán dữ liệu của bạn hoặc dùng dữ liệu đó cho quảng cáo.</p>

<h2>Vị trí chụp ảnh</h2>
<p>Palmy không yêu cầu vị trí hiện tại của bạn. Nếu bạn chọn lưu vị trí chụp ảnh, Palmy dùng GPS đã có trong ảnh. Tọa độ có thể được gửi đến dịch vụ bản đồ để tra địa chỉ. Địa điểm lưu cùng mục sẽ được đồng bộ; địa chỉ liên quan có thể được gửi cho nhà cung cấp AI khi bạn hỏi ảnh được chụp ở đâu. Bạn có thể xóa vị trí đã lưu mà không xóa ảnh.</p>

<h2>Lưu trữ ở đâu và trong bao lâu</h2>
<ul>
<li>Chúng tôi dùng dịch vụ lưu trữ đám mây của bên thứ ba để lưu và đồng bộ nội dung của bạn giữa các thiết bị.</li>
<li><b>Gói Miễn phí:</b> bản sao tệp trên đám mây (ảnh, PDF và ảnh thu nhỏ) bị xóa 7 ngày sau khi tải lên. Bản thân mục — chữ, tóm tắt và thông tin — vẫn được giữ và đồng bộ. Tệp trên thiết bị của bạn không bị ảnh hưởng.</li>
<li><b>Pro:</b> tệp trên đám mây được giữ khi gói còn hiệu lực. Khi gói kết thúc, tệp cũ hơn 7 ngày bị xóa sau 7 ngày ân hạn.</li>
<li>Mục bạn xóa sẽ bị gỡ bỏ; một dấu xóa được giữ tối đa 30 ngày để các thiết bị khác đồng bộ việc xóa.</li>
<li>Dữ liệu trên thiết bị ở lại đến khi bạn xóa. Dữ liệu của mỗi tài khoản trên một thiết bị được tách riêng và không bao giờ hiển thị cho tài khoản khác.</li>
</ul>

<h2>Những điều chúng tôi không làm</h2>
<p>Palmy không có quảng cáo, không theo dõi bạn trên ứng dụng hay trang web khác, và không dùng công cụ phân tích của bên thứ ba.</p>

<h2>Lựa chọn của bạn</h2>
<ul>
<li><b>Đăng xuất</b> bất cứ lúc nào; dữ liệu vẫn ở trên thiết bị nhưng ngừng đồng bộ.</li>
<li><b>Xóa tài khoản</b> trong ứng dụng (Tài khoản › Xóa tài khoản). Palmy xóa tài khoản và nội dung trên đám mây của bạn. Để tránh việc đặt lại hạn mức khi đăng ký lại, Palmy chỉ giữ mã định danh giả danh và số lượt đã dùng trong tuần cho đến khi sang tuần mới. Dữ liệu này không chứa địa chỉ email hay nội dung của bạn.</li>
<li><b>Xóa mọi thứ trên điện thoại này</b> trong Cài đặt sẽ xóa các mục, tệp và thông báo đã hẹn trên máy.</li>
<li>Bạn có thể tắt quyền thông báo, micro và nhận dạng giọng nói trong Cài đặt iOS.</li>
</ul>

<h2>Trẻ em</h2>
<p>Palmy không dành cho trẻ em dưới 13 tuổi và chúng tôi không cố ý thu thập dữ liệu của các em.</p>

<h2>Thay đổi</h2>
<p>Chúng tôi sẽ cập nhật trang này khi cách xử lý dữ liệu thay đổi và ghi lại ngày ở trên.</p>`,
    },
    terms: {
      title: "Điều khoản sử dụng",
      body: `
<p>Khi tạo tài khoản hoặc sử dụng Palmy, bạn đồng ý với các điều khoản này.</p>

<h2>Tài khoản của bạn</h2>
<p>Bạn cần có tài khoản để dùng Palmy. Hãy giữ an toàn thông tin đăng nhập; bạn chịu trách nhiệm về hoạt động trên tài khoản của mình. Bạn có thể xóa tài khoản bất cứ lúc nào trong ứng dụng.</p>

<h2>Nội dung của bạn</h2>
<p>Bạn vẫn sở hữu mọi thứ bạn lưu trong Palmy. Bạn cho phép chúng tôi lưu trữ, đồng bộ và xử lý nội dung đó chỉ để cung cấp dịch vụ cho bạn — ví dụ đọc tài liệu, chuyển giọng nói thành chữ, tóm tắt cuộc họp và tìm kiếm.</p>

<h2>Sử dụng hợp lệ</h2>
<p>Không dùng Palmy để vi phạm pháp luật, lưu nội dung bạn không có quyền, hoặc tấn công, làm quá tải hay dịch ngược dịch vụ. Chúng tôi có thể tạm khóa tài khoản vi phạm.</p>

<h2>Kết quả từ AI</h2>
<p>Tóm tắt, số tiền và ngày tháng được trích xuất, câu trả lời và bản ghi được tạo tự động và có thể sai hoặc thiếu. Hãy kiểm tra lại những thông tin quan trọng — như số tiền, hạn thanh toán và quyết định — với bản gốc. Palmy không đưa ra tư vấn tài chính, pháp lý hay y tế.</p>

<h2>Gói và đăng ký</h2>
<ul>
<li>Gói Miễn phí có giới hạn dùng AI và giọng nói mỗi tuần, và giữ bản sao tệp trên đám mây 7 ngày sau khi tải lên.</li>
<li>Palmy Pro là gói đăng ký tự động gia hạn mua qua Apple. Tiền được trừ vào Tài khoản Apple, gói tự gia hạn trừ khi bạn hủy ít nhất 24 giờ trước khi hết kỳ, và bạn có thể quản lý hoặc hủy trong cài đặt Tài khoản Apple. Hoàn tiền do Apple xử lý.</li>
<li>Giới hạn và tính năng có thể thay đổi; chúng tôi sẽ thông báo trong ứng dụng trước khi một thay đổi làm giảm quyền lợi của gói bạn đang dùng.</li>
</ul>

<h2>Tính sẵn sàng</h2>
<p>Chúng tôi cố gắng giữ Palmy ổn định nhưng không thể đảm bảo dịch vụ luôn sẵn sàng hoặc không có lỗi. Hãy giữ bản sao những thứ quan trọng.</p>

<h2>Trách nhiệm</h2>
<p>Palmy được cung cấp "nguyên trạng". Trong phạm vi pháp luật cho phép, chúng tôi không chịu trách nhiệm về thiệt hại gián tiếp, hệ quả hoặc mất dữ liệu phát sinh từ việc bạn sử dụng dịch vụ.</p>

<h2>Thay đổi và chấm dứt</h2>
<p>Chúng tôi có thể cập nhật các điều khoản này; tiếp tục sử dụng sau khi cập nhật nghĩa là bạn chấp nhận. Bạn có thể ngừng dùng Palmy và xóa tài khoản bất cứ lúc nào.</p>`,
    },
  },
};
