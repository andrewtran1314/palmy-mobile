type SummarySection = { heading: string; lines: readonly string[]; bullets?: true };

type DemoCopy = {
  sample: string;
  speech: {
    title: string; stages: readonly string[]; play: string; pause: string;
    raw: readonly { text: string; edit?: "filler" | "correction" }[];
    clean: string; caption: string; filler: string; correction: string; saved: string;
  };
  meeting: {
    title: string; formats: string; custom: string;
    styles: readonly { id: string; label: string; sections: readonly SummarySection[] }[];
  };
  ask: {
    title: string; questions: string; source: string;
    examples: readonly { id: string; question: string; answer: string; file: string; cite: string; excerpt: string }[];
  };
};

export const demoCopy = {
  en: {
    sample: "Interactive example",
    speech: {
      title: "Speak naturally. Keep the clean note.",
      stages: ["Speech", "Edits", "Clean note"],
      play: "Play", pause: "Pause",
      raw: [
        { text: "Um,", edit: "filler" },
        { text: " pick up the prescription on " },
        { text: "Thursday — actually,", edit: "correction" },
        { text: " Friday after work" },
      ],
      clean: "Pick up the prescription on Friday after work.",
      caption: "As spoken", filler: "Filler removed", correction: "Correction applied", saved: "Ready to save",
    },
    meeting: {
      title: "Same meeting. A different readout.",
      formats: "Summary format",
      custom: "Example instructions: Put risks first, then list owners.",
      styles: [
        { id: "daily", label: "Daily standup", sections: [
          { heading: "Outcomes", lines: ["The demo is set for Friday."] },
          { heading: "Progress", bullets: true, lines: ["Sam finished the onboarding flow."] },
          { heading: "Blockers", bullets: true, lines: ["The staging login is still broken."] },
          { heading: "Action items", bullets: true, lines: ["Fix staging access — Jordan"] },
        ] },
        { id: "todo", label: "To-do list", sections: [
          { heading: "To do", bullets: true, lines: ["Fix staging access — Jordan", "Send the demo to Sam — Alex, Friday"] },
        ] },
        { id: "email", label: "Email recap", sections: [
          { heading: "Subject: Friday demo", lines: ["Hi team,", "The onboarding flow is ready. Jordan is fixing staging access, and Alex will send the demo to Sam on Friday.", "Thanks!"] },
        ] },
        { id: "custom", label: "Custom", sections: [
          { heading: "Risk to watch", lines: ["We need working staging access for the Friday demo."] },
          { heading: "Who owns what", bullets: true, lines: ["Jordan · Staging access", "Alex · Send the demo to Sam on Friday"] },
        ] },
      ],
    },
    ask: {
      title: "Ask a question. Check the source.",
      questions: "Sample questions", source: "Source",
      examples: [
        { id: "bill", question: "How much was the electricity bill?", answer: "Your electricity bill was $68.40, due April 16.",
          file: "Electricity bill", cite: "p. 1", excerpt: "Total due: $68.40. Pay by April 16." },
        { id: "photo", question: "Where was the beach photo taken?", answer: "The photo’s saved location is Cannon Beach, Oregon.",
          file: "Weekend photo", cite: "Location", excerpt: "Cannon Beach, Oregon." },
        { id: "blocker", question: "What’s blocking the demo?", answer: "The staging login is broken. Jordan is fixing access before Friday’s demo.",
          file: "Product standup", cite: "[02:14]", excerpt: "“Staging login is still broken. I’ll fix access before Friday’s demo.” — Jordan" },
      ],
    },
  },
  vi: {
    sample: "Ví dụ tương tác",
    speech: {
      title: "Cứ nói tự nhiên. Giữ lại câu gọn gàng.",
      stages: ["Lời nói", "Chỉnh sửa", "Ghi chú"],
      play: "Phát", pause: "Tạm dừng",
      raw: [
        { text: "ừm", edit: "filler" },
        { text: " ghé lấy thuốc " },
        { text: "thứ Năm — à không,", edit: "correction" },
        { text: " thứ Sáu sau giờ làm" },
      ],
      clean: "Ghé lấy thuốc thứ Sáu sau giờ làm.",
      caption: "Lời nói gốc", filler: "Bỏ từ đệm", correction: "Giữ ý đã sửa", saved: "Sẵn sàng lưu",
    },
    meeting: {
      title: "Cùng một cuộc họp, nhiều cách tóm tắt.",
      formats: "Định dạng tóm tắt",
      custom: "Yêu cầu mẫu: Nêu rủi ro trước, rồi liệt kê người phụ trách.",
      styles: [
        { id: "daily", label: "Họp hằng ngày", sections: [
          { heading: "Kết quả", lines: ["Đã chốt demo vào thứ Sáu."] },
          { heading: "Tiến độ", bullets: true, lines: ["Linh đã xong luồng hướng dẫn ban đầu."] },
          { heading: "Vướng mắc", bullets: true, lines: ["Chưa đăng nhập được vào môi trường thử nghiệm."] },
          { heading: "Việc cần làm", bullets: true, lines: ["Sửa quyền truy cập môi trường thử nghiệm — Minh"] },
        ] },
        { id: "todo", label: "Việc cần làm", sections: [
          { heading: "Danh sách việc", bullets: true, lines: ["Sửa quyền truy cập môi trường thử nghiệm — Minh", "Gửi bản demo cho Linh — An, thứ Sáu"] },
        ] },
        { id: "email", label: "Tóm tắt qua email", sections: [
          { heading: "Tiêu đề: Demo thứ Sáu", lines: ["Chào mọi người,", "Luồng hướng dẫn ban đầu đã xong. Minh đang sửa quyền truy cập môi trường thử nghiệm. An sẽ gửi bản demo cho Linh vào thứ Sáu.", "Cảm ơn mọi người!"] },
        ] },
        { id: "custom", label: "Tùy chỉnh", sections: [
          { heading: "Rủi ro cần theo dõi", lines: ["Buổi demo thứ Sáu cần quyền truy cập môi trường thử nghiệm."] },
          { heading: "Ai phụ trách việc gì", bullets: true, lines: ["Minh · Sửa quyền truy cập", "An · Gửi bản demo cho Linh vào thứ Sáu"] },
        ] },
      ],
    },
    ask: {
      title: "Đặt câu hỏi. Mở nguồn để đối chiếu.",
      questions: "Câu hỏi mẫu", source: "Nguồn",
      examples: [
        { id: "bill", question: "Hóa đơn tiền điện bao nhiêu?", answer: "Hóa đơn tiền điện là 486.000 ₫, đến hạn ngày 16 tháng 4.",
          file: "Hóa đơn tiền điện", cite: "Trang 1", excerpt: "Tổng tiền phải trả: 486.000 ₫. Hạn thanh toán: 16 tháng 4." },
        { id: "photo", question: "Ảnh bãi biển chụp ở đâu?", answer: "Vị trí đã lưu của ảnh là bãi biển Mỹ Khê, Đà Nẵng.",
          file: "Ảnh cuối tuần", cite: "Vị trí", excerpt: "Bãi biển Mỹ Khê, Sơn Trà, Đà Nẵng." },
        { id: "blocker", question: "Buổi demo đang vướng gì?", answer: "Chưa đăng nhập được vào môi trường thử nghiệm. Minh sẽ sửa quyền truy cập trước buổi demo thứ Sáu.",
          file: "Họp nhóm sản phẩm", cite: "[02:14]", excerpt: "“Vẫn chưa đăng nhập được vào môi trường thử nghiệm. Mình sẽ sửa quyền truy cập trước buổi demo thứ Sáu.” — Minh" },
      ],
    },
  },
} as const satisfies Record<"en" | "vi", DemoCopy>;
