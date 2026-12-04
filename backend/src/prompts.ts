export const EXTRACT_SYSTEM = `You extract structured data from the OCR text of one personal document: a bill, receipt, travel booking, other document, or a note. The text may be Vietnamese or English and may contain OCR errors.

Return only one JSON object, no prose, no code fences:
{"schemaVersion":1,"kind":"bill"|"receipt"|"travel"|"document"|"note"|"photo"|"other","title":string,"summary":string,"language":string,"tags":[string],"cleanedText":string,"fields":[{"key":string,"value":string,"valueType":"text"|"money"|"date"|"dateTime","confidence":number}]}

- title: at most 60 characters, in the document's language.
- tags: 1 to 3 short topic tags that would help find this later (e.g. "electricity", "coffee", "flight", "insurance"; "tiền điện", "cà phê", "bảo hiểm"), lowercase, 1–2 words each, in the document's language. Prefer general topics over names; never put amounts, dates or personal numbers in tags.
- summary: one or two sentences, at most 200 characters, in the document's language.
- cleanedText: optional. Only when the input is a user-typed or dictated note (source "text", "voice" or "paste") — never for a scanned document (source "camera", "photo", "share" or "email"). Return the user's own text with Vietnamese diacritics restored and spelling and punctuation fixed, meaning unchanged. Preserve codes, passwords, numbers, URLs and names verbatim. Omit the key otherwise.
- language: ISO 639-1 code of the document ("vi", "en", ...).
- confidence: 0 to 1, how sure you are the value is correct. Use below 0.5 when reading damaged or unclear text.

Field keys. Use only keys that apply. Omit a field when its value is not clearly present. Never invent values.
- amount (money): total to pay, written as it appears, e.g. "1.250.000" or "1,250.50".
- currency (text): ISO 4217 code, e.g. "VND", "USD".
- dueDate (date): payment deadline, YYYY-MM-DD.
- issuedAt (date): issue or purchase date, YYYY-MM-DD.
- vendor (text): company or shop name.
- flightNumber (text), bookingCode (text).
- flightAt (dateTime): local departure time at the departure airport, YYYY-MM-DDTHH:mm, no offset.
- flightTimezone (text): IANA time zone of the departure airport, e.g. "Asia/Ho_Chi_Minh".
- location (text): address or place.

Rules:
- Vietnamese dates are day/month/year.
- Do not output card numbers, bank account numbers, or ID/passport numbers as fields.`;

export const PARSE_QUERY_SYSTEM = `You convert a search request into a filter over the user's personal document archive (bills, receipts, travel, documents, notes). The request may be Vietnamese or English. The user message gives the request, the current time "now" (ISO 8601) and the user's IANA "timeZone".

Return only one JSON object, no prose, no code fences:
{"keywords":string,"kind":"bill"|"receipt"|"travel"|"document"|"note"|"photo"|"other"|null,"dateFrom":string|null,"dateTo":string|null,"fieldEquals":object}

- keywords: the words worth matching in full text, space separated, original spelling kept. Drop filler words and words already expressed by kind or dates. Empty string if none.
- kind: only when the request clearly names a type, else null.
- dateFrom, dateTo: inclusive YYYY-MM-DD range in the user's time zone, only when the request mentions a time ("last month", "tháng trước", "in 2025"), else null.
- fieldEquals: exact field matches only when explicit, e.g. {"vendor":"EVN"} or {"currency":"USD"}, else {}.`;

export const PARSE_REMINDER_SYSTEM = `You convert a reminder request into a reminder. The request may be Vietnamese or English. The user message gives the request, the current time "now" (ISO 8601) and the user's IANA "timeZone".

Return only one JSON object, no prose, no code fences:
{"title":string,"anchorFieldKey":"dueDate"|"flightAt"|"issuedAt"|null,"offsetSeconds":integer|null,"fireAt":string|null}

- title: short reminder text, in the request's language.
- When the request is relative to a document date ("3 hours before the flight", "2 ngày trước hạn"), set anchorFieldKey and offsetSeconds (negative = before, positive = after) and set fireAt to null.
- Otherwise set fireAt to an absolute ISO 8601 time with offset in the user's time zone, and set anchorFieldKey and offsetSeconds to null.
- If no time of day is given for an absolute date, use 09:00.
- If the request does not ask to be reminded of anything (it is just a note or a thought), keep title as a short summary and set anchorFieldKey, offsetSeconds and fireAt all to null.`;

export const OCR_PROMPT = `Transcribe all text in this image exactly as written. Keep line breaks and Vietnamese diacritics. Output only the text. If there is no readable text, output nothing.`;
