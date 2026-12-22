import type { UserDeps } from "./userSync";

export function emailDeliveryReady(env: Env): boolean {
  return Boolean(env.RESEND_API_KEY?.trim() && env.EMAIL_FROM?.trim());
}

async function send(deps: UserDeps, to: string, message: {
  subject: string; text: string; html?: string;
}, idempotencyKey: string): Promise<boolean> {
  if (!emailDeliveryReady(deps.env)) return false;
  try {
    const response = await deps.fetchFn("https://api.resend.com/emails", {
      method: "POST",
      headers: {
        Authorization: `Bearer ${deps.env.RESEND_API_KEY!.trim()}`,
        "Content-Type": "application/json",
        "Idempotency-Key": idempotencyKey,
      },
      body: JSON.stringify({ from: deps.env.EMAIL_FROM!.trim(), to: [to], ...message }),
      signal: AbortSignal.timeout(8_000),
    });
    return response.ok;
  } catch {
    return false;
  }
}

export function sendSignInCode(deps: UserDeps, email: string, code: string,
                               challengeId: string, vietnamese: boolean): Promise<boolean> {
  const subject = vietnamese ? "Mã đăng nhập Palmy" : "Your Palmy sign-in code";
  const instruction = vietnamese
    ? "Nhập mã này trong Palmy. Mã có hiệu lực trong 10 phút."
    : "Enter this code in Palmy. It expires in 10 minutes.";
  const notice = vietnamese
    ? "Nếu không yêu cầu mã, bạn có thể bỏ qua email này."
    : "If you didn’t request a code, you can ignore this email.";
  return send(deps, email, {
    subject, text: `${code}\n\n${instruction}\n\n${notice}`,
    html: `<main style="max-width:480px;margin:24px auto;padding:24px;background:#faf9f7;color:#1a1814;font:16px system-ui,sans-serif"><div style="font-weight:700">Palmy</div><h1 style="font-size:24px">${subject}</h1><p>${instruction}</p><p style="font:700 32px monospace">${code}</p><p>${notice}</p></main>`,
  }, `sign-in-code/${challengeId}`);
}

export function welcomeNewUser(deps: UserDeps, email: string | null, userId: string): void {
  if (!email || !emailDeliveryReady(deps.env)) return;
  const en = "A thought, a receipt, or something you agreed in a meeting — give it a place you can find again. Open Palmy and save your first note.";
  const vi = "Một ý nghĩ, một hóa đơn hay điều vừa chốt trong cuộc họp — lưu lại để lúc cần còn tìm được. Mở Palmy và lưu ghi chú đầu tiên của bạn.";
  const task = send(deps, email, {
    subject: "Welcome to Palmy | Chào mừng bạn đến với Palmy",
    text: `Welcome to Palmy\n\n${en}\n\nChào mừng bạn đến với Palmy\n\n${vi}`,
    html: `<main style="max-width:480px;margin:24px auto;padding:24px;background:#faf9f7;color:#1a1814;font:16px system-ui,sans-serif"><div style="font-weight:700">Palmy</div><section lang="en"><h1 style="font-size:26px">Welcome to Palmy</h1><p>${en}</p></section><hr style="border:0;border-top:1px solid #ded9cf"><section lang="vi"><h2 style="font-size:22px">Chào mừng bạn đến với Palmy</h2><p>${vi}</p></section></main>`,
  }, `welcome/${userId}`);
  deps.waitUntil?.(task);
}
