import Foundation
import PalmyCore
import GRDB
import UIKit
import CryptoKit

#if DEBUG
/// Seeds the v3 mockup content when `-PalmyDemoData` is passed.
/// Dates are anchored to `env.now` so `-PalmyNow` produces the mockup's
/// exact relative story (Today = Thu 3 Dec).
enum DemoData {

    static func seedIfRequested(env: AppEnvironment) {
        let args = ProcessInfo.processInfo.arguments
        guard args.contains("-PalmyDemoData") else { return }
        Inbox().clear() // stale share-extension payloads survive reinstalls
        seed(env: env)
    }

    /// Inserts the full demo set exactly once — a no-op when any item exists.
    static func seed(env: AppEnvironment) {
        guard let seeded = try? env.db.queue.read({ d in
            try Bool.fetchOne(d, sql: "SELECT EXISTS(SELECT 1 FROM item)")
        }), !seeded else { return }

        let now = env.now()
        let cal = Calendar.current
        let dev = env.deviceId
        func day(_ offset: Int, hour: Int = 9, minute: Int = 0) -> Date {
            let start = cal.startOfDay(for: now)
            return cal.date(byAdding: .day, value: offset, to: start)!
                .addingTimeInterval(TimeInterval(hour * 3600 + minute * 60))
        }
        func isoDT(_ d: Date) -> String {
            let f = ISO8601DateFormatter()
            return f.string(from: d)
        }
        func iso(_ d: Date) -> String {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.dateFormat = "yyyy-MM-dd"
            return f.string(from: d)
        }
        func field(_ itemId: UUID, _ key: String, _ value: String,
                   type: FieldValueType = .text, conf: Double = 0.95,
                   origin: FieldOrigin = .ai) -> ExtractedField {
            ExtractedField(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                           deviceId: dev, itemId: itemId, key: key, value: value,
                           valueType: type, confidence: conf, origin: origin)
        }
        func item(_ title: String, _ kind: ItemKind, _ status: ItemStatus,
                  created: Date, summary: String = "") -> Item {
            Item(id: UUID(), createdAt: created, updatedAt: now, deletedAt: nil,
                 deviceId: dev, source: .camera, kind: kind, title: title,
                 summary: summary, rawText: "", language: "vi", status: status,
                 contentHash: UUID().uuidString, duplicateOf: nil)
        }

        // 1. Water bill — overdue 2 days
        let water = item("Water bill", .bill, .ready, created: day(-4))
        let waterFields = [
            field(water.id, "vendor", "Hawacom"),
            field(water.id, "amount", "186,000 ₫", type: .money),
            field(water.id, "dueDate", iso(day(-2)), type: .date),
            field(water.id, "billingPeriod", "Nov 2026"),
        ]
        // 2. Electricity — due in 4 days, suggested reminder
        let elec = item("Electricity bill", .bill, .ready, created: day(-2), summary: "EVN Hà Nội")
        let elecFields = [
            field(elec.id, "vendor", "EVN Hà Nội"),
            field(elec.id, "amount", "1,284,500 ₫", type: .money),
            field(elec.id, "dueDate", iso(day(4)), type: .date),
            field(elec.id, "billingPeriod", "Nov 2026"),
        ]
        // 3. Flight — Tue 8 Dec 07:30
        let flight = item("VN 255", .travel, .ready, created: day(-1))
        let flightFields = [
            field(flight.id, "from", "HAN"),
            field(flight.id, "to", "SGN"),
            field(flight.id, "flightAt", isoDT(day(5, hour: 7, minute: 30)), type: .dateTime),
            field(flight.id, "bookingCode", "ABC123"),
        ]
        // 4. Internet — due in 9 days
        let net = item("Internet bill", .bill, .ready, created: day(-3))
        let netFields = [
            field(net.id, "vendor", "FPT"),
            field(net.id, "amount", "265,000 ₫", type: .money),
            field(net.id, "dueDate", iso(day(9)), type: .date),
        ]
        // 5. Coffee receipt — today 08:12
        let coffee = item("Highlands Coffee", .receipt, .ready,
                          created: now.addingTimeInterval(-28 * 60))
        let coffeeFields = [field(coffee.id, "amount", "89,000 ₫", type: .money)]
        // 6. VAT invoice — needsReview (low-confidence amount)
        let vat = item("VAT invoice", .receipt, .needsReview, created: day(-1))
        let vatFields = [
            field(vat.id, "vendor", "Điện Máy Xanh", conf: 0.9),
            field(vat.id, "amount", "4,320,000 ₫", type: .money, conf: 0.5),
        ]
        // 7. Passport — yesterday
        let passport = item("Passport", .document, .ready, created: day(-1, hour: 18))
        // 8. Processing item
        let proc = item("Scan · just now", .other, .processing, created: now)
        // 9. November coffee receipts (for the Ask "Coffee spending in November" answer)
        //    — 5 receipts, 412,000 ₫ total (89+75+64+95+89).
        let receipts: [(String, Int, Int, String)] = [
            ("Highlands Coffee", 5, -28, "89,000 ₫"),
            ("Highlands Coffee", 12, -21, "89,000 ₫"),
            ("Phúc Long", 18, -15, "75,000 ₫"),
            ("The Coffee House", 25, -8, "64,000 ₫"),
            ("Katinat", 28, -5, "95,000 ₫"),
        ]
        var coffeeReceipts: [(Item, [ExtractedField])] = []
        for (title, _, offset, amount) in receipts {
            let r = item(title, .receipt, .ready,
                         created: day(offset, hour: 8),
                         summary: title.contains("Coffee") ? "" : "Coffee receipt")
            coffeeReceipts.append((r, [field(r.id, "amount", amount, type: .money),
                                       field(r.id, "vendor", title)]))
        }

        do {
            try env.repo.insert(water, attachments: []); try env.repo.setFields(itemId: water.id, waterFields)
            try env.repo.insert(elec, attachments: []); try env.repo.setFields(itemId: elec.id, elecFields)
            if let att = Self.makeBillAttachment(itemId: elec.id, deviceId: dev, now: now,
                                                 filesDir: env.filesDir) {
                try env.db.queue.write { d in try att.insert(d) }
            }
            try env.repo.insert(flight, attachments: []); try env.repo.setFields(itemId: flight.id, flightFields)
            try env.repo.insert(net, attachments: []); try env.repo.setFields(itemId: net.id, netFields)
            try env.repo.insert(coffee, attachments: []); try env.repo.setFields(itemId: coffee.id, coffeeFields)
            try env.repo.insert(vat, attachments: []); try env.repo.setFields(itemId: vat.id, vatFields)
            try env.repo.insert(passport, attachments: [])
            try env.repo.insert(proc, attachments: [])
            // 3-page scan + a real PDF for the attachment viewer.
            var tax = item("Tax return 2024", .document, .ready, created: day(-2, hour: 14))
            tax.rawText = "Personal income tax return 2024. Taxable income 482,000,000 ₫. Refund due 12,400,000 ₫."
            try env.repo.insert(tax, attachments: [])
            try env.repo.setFields(itemId: tax.id, [
                field(tax.id, "issuedAt", iso(day(-30)), type: .date),
            ])
            for page in 0..<3 {
                if let att = Self.makePageAttachment(itemId: tax.id, pageIndex: page,
                                                     name: "demo-tax-\(page).png",
                                                     deviceId: dev, now: now,
                                                     filesDir: env.filesDir) {
                    try env.db.queue.write { d in try att.insert(d) }
                }
            }
            var lease = item("Lease agreement", .document, .ready, created: day(-6))
            lease.rawText = "Residential lease agreement. 12-month term, monthly rent 9,500,000 ₫, deposit two months. Signed by both parties."
            try env.repo.insert(lease, attachments: [])
            try env.repo.setFields(itemId: lease.id, [
                field(lease.id, "issuedAt", iso(day(-90)), type: .date),
            ])
            if let att = Self.makePDFAttachment(itemId: lease.id, name: "demo-lease.pdf",
                                                deviceId: dev, now: now,
                                                filesDir: env.filesDir) {
                try env.db.queue.write { d in try att.insert(d) }
            }
            if ProcessInfo.processInfo.arguments.contains("-PalmyDemoFilePreviews") {
                var itinerary = item("Travel itinerary", .document, .ready, created: now)
                itinerary.rawText = "Da Nang to Ho Chi Minh City. Check in at Terminal 1."
                if let att = Self.makePDFAttachment(itemId: itinerary.id, name: "demo-itinerary.pdf",
                                                    deviceId: dev, now: now, filesDir: env.filesDir) {
                    try FileManager.default.removeItem(at: att.fileURL(filesDir: env.filesDir))
                    try env.repo.insert(itinerary, attachments: [att])
                }
            }
            for (r, fields) in coffeeReceipts {
                try env.repo.insert(r, attachments: [])
                try env.repo.setFields(itemId: r.id, fields)
            }
            // Notes for the Notes screen.
            var note1 = item("Mum's coffee order", .note, .ready, created: day(-1, hour: 15))
            note1.rawText = "Trung Nguyên Legend #4, two bags. Pick up Saturday."
            note1.source = .text
            var note2 = item("Voice note", .note, .ready, created: day(-1, hour: 21))
            note2.rawText = "Ideas for the weekend market list"
            note2.source = .voice
            let noteAttachments = ProcessInfo.processInfo.arguments.contains("-PalmyPortraitNote")
                ? [Self.makePageAttachment(itemId: note1.id, pageIndex: 0,
                                           name: "demo-coffee-order.png", deviceId: dev, now: now,
                                           filesDir: env.filesDir, height: 620)].compactMap { $0 }
                : []
            try env.repo.insert(note1, attachments: noteAttachments)
            try env.repo.insert(note2, attachments: [])
            // Long note — exercises the 8-line collapse + formatted blocks.
            var note3 = item("Weekend market list", .note, .ready, created: now.addingTimeInterval(-45 * 60))
            note3.source = .voice
            note3.summary = """
            Weekend market run.

            Fruit and veg
            • Mangoes, three ripe ones
            • Spring onions and coriander
            • A bag of limes
            • Baby spinach for salads

            Pantry
            1. Jasmine rice, 2 kg
            2. Fish sauce
            3. Palm sugar

            Reminder: the stall near the gate has the good mangoes. Go before 9am or they're gone.
            """
            note3.rawText = """
            Weekend market run.

            **Fruit and veg**
            - Mangoes, three ripe ones
            - Spring onions and coriander
            - A bag of limes
            - Baby spinach for salads

            **Pantry**
            1. Jasmine rice, 2 kg
            2. Fish sauce
            3. Palm sugar

            Reminder: the stall near the gate has the good mangoes. Go before 9am or they're gone.
            """
            try env.repo.insert(note3, attachments: [])
            try env.repo.setFields(itemId: note3.id,
                                   [field(note3.id, "durationSeconds", "42", origin: .user)])
            try env.repo.setFields(itemId: note2.id,
                                   [field(note2.id, "durationSeconds", "18", origin: .user)])
            if ProcessInfo.processInfo.arguments.contains("-PalmyLegacyNoteDemo") {
                var note = item("Incorrect bill title", .bill, .needsReview, created: now,
                                summary: "Incorrect AI summary")
                note.source = .text
                note.rawText = """
                Weekend market

                Bring a tote and pick up the order at stall 214.

                - 2 kg jasmine rice
                - 3 ripe mangoes
                - [x] Confirm pickup with Minh

                Pickup code: `HN-0042`
                """
                try env.repo.insert(note, attachments: [])
                try env.repo.setFields(itemId: note.id, [
                    field(note.id, "amount", "214", type: .money),
                    field(note.id, "dueDate", iso(day(1)), type: .date),
                ])
            }
            if ProcessInfo.processInfo.arguments.contains("-PalmyLegacyDocumentDemo") {
                var document = item("Tài liệu poker WSOP", .document, .ready, created: now, summary: """
                Tài liệu tiếng Việt về các ván poker tại WSOP 2014.
                - Bộ video có phụ đề và bản PDF, giá 120K.
                - Phân tích 54 ván đấu và giải thích thuật ngữ.
                """)
                document.rawText = document.summary
                try env.repo.insert(document, attachments: [])
                try env.repo.setFields(itemId: document.id, [
                    field(document.id, "amount", "120K", type: .money),
                    field(document.id, "currency", "VND"),
                    field(document.id, "hands", "54"),
                ])
            }
            // Suggested reminder on the electricity bill — Sat 5 Dec 09:00
            let reminder = Reminder(
                id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                deviceId: dev, itemId: elec.id, title: "Electricity bill",
                anchorFieldKey: "dueDate", offsetSeconds: nil,
                fireAt: day(2, hour: 9), timeZoneId: TimeZone.current.identifier,
                origin: .suggested, state: .suggested, notificationId: nil)
            // Overdue + upcoming scheduled reminders for the Reminders screen.
            let waterRemind = Reminder(
                id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                deviceId: dev, itemId: water.id, title: "Water bill",
                anchorFieldKey: nil, offsetSeconds: nil,
                fireAt: day(-1, hour: 20), timeZoneId: TimeZone.current.identifier,
                origin: .user, state: .scheduled, notificationId: nil)
            let flightRemind = Reminder(
                id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                deviceId: dev, itemId: flight.id, title: "Flight VN 255",
                anchorFieldKey: "flightAt", offsetSeconds: -10800,
                fireAt: day(5, hour: 4, minute: 30), timeZoneId: TimeZone.current.identifier,
                origin: .user, state: .scheduled, notificationId: nil)
            try env.db.queue.write { d in
                try reminder.insert(d); try waterRemind.insert(d); try flightRemind.insert(d)
            }
            // Demo tags (1–3 per item).
            let tagSets: [(UUID, [String])] = [
                (water.id, ["water", "home"]),
                (elec.id, ["electricity", "home"]),
                (flight.id, ["flight", "work"]),
                (net.id, ["internet", "home"]),
                (coffee.id, ["coffee"]),
                (vat.id, ["tax"]),
                (passport.id, ["passport", "id"]),
                (tax.id, ["tax"]),
                (lease.id, ["home"]),
                (note1.id, ["family"]),
                (note2.id, ["car"]),
            ] + coffeeReceipts.map { ($0.0.id, ["coffee"]) }
            for (id, names) in tagSets {
                for n in names {
                    try env.repo.addTag(itemId: id, name: n, origin: .ai,
                                        deviceId: dev, now: now)
                }
            }
            // Demo subscriptions: soon-renewing, active, trial and cancelled.
            let subs: [Subscription] = [
                Subscription(id: UUID(), createdAt: day(-90), updatedAt: now,
                             deletedAt: nil, deviceId: dev, name: "Netflix",
                             amount: "260000", currency: "VND", cycle: .month,
                             anchorDay: cal.component(.day, from: day(3)),
                             nextRenewal: day(3), status: .active),
                Subscription(id: UUID(), createdAt: day(-200), updatedAt: now,
                             deletedAt: nil, deviceId: dev, name: "iCloud+",
                             amount: "29000", currency: "VND", cycle: .month,
                             anchorDay: cal.component(.day, from: day(12)),
                             nextRenewal: day(12), status: .active),
                Subscription(id: UUID(), createdAt: day(-30), updatedAt: now,
                             deletedAt: nil, deviceId: dev, name: "Gym membership",
                             amount: "1500000", currency: "VND", cycle: .month,
                             anchorDay: cal.component(.day, from: day(25)),
                             nextRenewal: day(25), status: .active),
                Subscription(id: UUID(), createdAt: day(-14), updatedAt: now,
                             deletedAt: nil, deviceId: dev, name: "FPT Play",
                             amount: "88000", currency: "VND", cycle: .month,
                             anchorDay: cal.component(.day, from: day(6)),
                             nextRenewal: day(6), trialEndsAt: day(1),
                             status: .active),
                Subscription(id: UUID(), createdAt: day(-300), updatedAt: day(-20),
                             deletedAt: nil, deviceId: dev, name: "Spotify",
                             amount: "59000", currency: "VND", cycle: .month,
                             anchorDay: cal.component(.day, from: day(-10)),
                             nextRenewal: day(-10), status: .cancelled),
            ]
            try env.db.queue.write { d in for s in subs { try s.insert(d) } }
        } catch {
            NSLog("DemoData seed failed: \(error)")
        }
        // Seed races the launch-time advanceSubscriptions task — materialize
        // the renewal reminders now that the subs exist.
        env.advanceSubscriptions()
    }

    /// `-PalmyDemoMeeting` seeds three meetings for the ask-feature screens:
    /// a finished one (summary + ask.suggestions chips), a failed one
    /// ("Couldn't summarize" + Retry) and a no-speech one.
    static func seedMeetingsIfRequested(env: AppEnvironment) {
        guard ProcessInfo.processInfo.arguments.contains("-PalmyDemoMeeting") else { return }
        guard ((try? env.repo.meetingItems()) ?? []).isEmpty else { return }
        let now = env.now()
        let dev = env.deviceId
        do {
            let transcript = [
                "[0:00] Alright, Q1 budget review. Mai, walk us through the numbers.",
                "[0:34] Marketing is 12% over — the Tet campaign ran long. I'd keep it.",
                "[1:12] Agreed, but we freeze new spend until February.",
                "[1:40] Linh owns the onboarding flow for the beta, Duy takes the crash fixes.",
                "[2:05] We ship the beta on Friday. Launch email goes out the same morning.",
                "[2:48] I'll send the deck by Friday and flag the pricing question for next week.",
                "[3:15] Decision: keep the Tet campaign, freeze new marketing spend, ship Friday.",
            ].joined(separator: "\n")
            let done = Item(id: UUID(), createdAt: now.addingTimeInterval(-3 * 3600),
                            updatedAt: now, deletedAt: nil, deviceId: dev,
                            source: .meeting, kind: .meeting,
                            title: "Q1 budget review",
                            summary: "- Keep the Tet campaign, freeze new marketing spend until February\n- Beta ships Friday; Linh owns onboarding, Duy owns crash fixes\n- Mai sends the deck Friday and raises pricing next week",
                            rawText: transcript, language: "en", status: .ready,
                            contentHash: nil, duplicateOf: nil)
            try env.repo.insert(done, attachments: [])
            try env.repo.setFields(itemId: done.id, [
                ExtractedField(id: UUID(), createdAt: now, updatedAt: now,
                               deletedAt: nil, deviceId: dev, itemId: done.id,
                               key: "durationSeconds", value: "221",
                               valueType: .text, confidence: 1, origin: .ai),
                ExtractedField(id: UUID(), createdAt: now, updatedAt: now,
                               deletedAt: nil, deviceId: dev, itemId: done.id,
                               key: MeetingItem.askSuggestionsKey,
                               value: "[\"What did we decide about marketing spend?\",\"Who owns the beta launch?\",\"What slipped to next week?\"]",
                               valueType: .text, confidence: 1, origin: .ai),
            ])
            let failed = Item(id: UUID(), createdAt: now.addingTimeInterval(-26 * 3600),
                              updatedAt: now, deletedAt: nil, deviceId: dev,
                              source: .meeting, kind: .meeting,
                              title: "Design sync", summary: "",
                              rawText: transcript, language: "en",
                              status: .failed, contentHash: nil, duplicateOf: nil)
            try env.repo.insert(failed, attachments: [])
            let silent = Item(id: UUID(), createdAt: now.addingTimeInterval(-50 * 3600),
                              updatedAt: now, deletedAt: nil, deviceId: dev,
                              source: .meeting, kind: .meeting,
                              title: "Hallway chat", summary: MeetingItem.noSpeechSummary,
                              rawText: "", language: nil, status: .ready,
                              contentHash: nil, duplicateOf: nil)
            try env.repo.insert(silent, attachments: [])
            let quota = ProcessInfo.processInfo.arguments.contains("-PalmyDemoSummaryQuota")
            if quota || ProcessInfo.processInfo.arguments.contains("-PalmyDemoSummaryLoading") {
                let loading = Item(id: UUID(), createdAt: now, updatedAt: now,
                                   deletedAt: nil, deviceId: dev, source: .meeting, kind: .meeting,
                                   title: "Vietnamese Greetings and Introductions", summary: "",
                                   rawText: "[0:00] Xin chào. Rất vui được gặp bạn.", language: "vi",
                                   status: quota ? .captured : .processing,
                                   contentHash: nil, duplicateOf: nil)
                let job = AIJob(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                                deviceId: dev, itemId: loading.id, type: .extract,
                                state: .queued, attempts: 0, lastError: quota ? "quotaExceeded:ai" : nil,
                                nextAttemptAt: .distantFuture)
                try env.repo.insert(loading, attachments: [])
                try env.db.queue.write { db in try job.insert(db) }
                if quota {
                    let document = Item(id: UUID(), createdAt: now.addingTimeInterval(-60),
                                        updatedAt: now, deletedAt: nil, deviceId: dev,
                                        source: .text, kind: .document, title: "Project handout",
                                        summary: "", rawText: "Project planning and dates",
                                        language: "en", status: .captured,
                                        contentHash: nil, duplicateOf: nil)
                    try env.repo.insert(document, attachments: [])
                    try env.db.queue.write { db in
                        try AIJob(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                                  deviceId: dev, itemId: document.id, type: .extract,
                                  state: .queued, attempts: 0, lastError: "quotaExceeded:ai",
                                  nextAttemptAt: .distantFuture).insert(db)
                    }
                }
            }
        } catch {
            NSLog("DemoData meetings seed failed: \(error)")
        }
    }

    /// Renders a simple demo bill image (UIGraphicsImageRenderer) and registers
    /// it as the item's first attachment so the "Original" thumbnail appears.
    private static func makeBillAttachment(itemId: UUID, deviceId: String, now: Date,
                                           filesDir: URL) -> Attachment? {
        makePageAttachment(itemId: itemId, pageIndex: 0, name: "demo-elec.png",
                           deviceId: deviceId, now: now, filesDir: filesDir)
    }

    /// Renders a simple demo page image and registers it as an attachment.
    private static func makePageAttachment(itemId: UUID, pageIndex: Int, name: String,
                                           deviceId: String, now: Date,
                                           filesDir: URL, height: CGFloat = 320) -> Attachment? {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 240, height: height))
        let data = renderer.pngData { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 240, height: height))
            UIColor(white: 0.75, alpha: 1).setFill()
            for i in 0..<9 {
                let y = 24 + i * 30
                ctx.fill(CGRect(x: 20, y: y, width: i == 0 ? 120 : 200 - (i % 3) * 30, height: 6))
            }
            UIColor.black.setFill()
            ctx.fill(CGRect(x: 20, y: 24, width: 90, height: 10))
            UIColor(white: 0.55, alpha: 1).setFill()
            ctx.fill(CGRect(x: 200, y: height - 24, width: 24, height: 12)) // page mark
        }
        let path = filesDir.appendingPathComponent(name)
        do { try data.write(to: path) } catch { return nil }
        return Attachment(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                          deviceId: deviceId, itemId: itemId, localPath: name,
                          mime: "image/png", byteSize: data.count,
                          sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
                          pageIndex: pageIndex, thumbnailPath: nil, remoteKey: nil)
    }

    /// A real 2-page embedded-text PDF so the viewer exercises PDFKit.
    private static func makePDFAttachment(itemId: UUID, name: String,
                                          deviceId: String, now: Date,
                                          filesDir: URL) -> Attachment? {
        let bounds = CGRect(x: 0, y: 0, width: 612, height: 792)
        let data = UIGraphicsPDFRenderer(bounds: bounds).pdfData { ctx in
            let pages: [[String]] = [
                ["RESIDENTIAL LEASE AGREEMENT", "",
                 "Property: 24 Ngõ Huế, Hai Bà Trưng, Hà Nội",
                 "Tenant: Chí Quang", "Term: 12 months",
                 "Monthly rent: 9,500,000 ₫", "Deposit: two months"],
                ["SIGNATURES", "", "Landlord: ______________",
                 "Tenant:   ______________", "Date: ____ / ____ / ______"],
            ]
            for lines in pages {
                ctx.beginPage()
                var y: CGFloat = 72
                for line in lines {
                    let isTitle = line == line.uppercased() && !line.isEmpty && y < 200
                    let font = isTitle ? UIFont.boldSystemFont(ofSize: 20)
                                       : UIFont.systemFont(ofSize: 14)
                    line.draw(at: CGPoint(x: 72, y: y), withAttributes: [.font: font])
                    y += isTitle ? 40 : 30
                }
            }
        }
        let path = filesDir.appendingPathComponent(name)
        do { try data.write(to: path) } catch { return nil }
        return Attachment(id: UUID(), createdAt: now, updatedAt: now, deletedAt: nil,
                          deviceId: deviceId, itemId: itemId, localPath: name,
                          mime: "application/pdf", byteSize: data.count,
                          sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined(),
                          pageIndex: -1, thumbnailPath: nil, remoteKey: nil)
    }
}
#endif
