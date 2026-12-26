import Foundation

// The Test Mac standard (standards/test-mac): what a project tests, on which Mac and when. steerify.json → "testPlan".
// Claude writes it when the standard is installed (set_test_plan); you move a part to the other Mac; sessions send a part
// by its id (test_on_mac part:…), so nobody works out again how to build and start it.

struct TestPlanPart: Codable, Hashable, Identifiable {
    enum Place: String, Codable { case testmac, here }
    /// feature = with every feature that touches it · before-release = when you press Ship · release = the released copy itself, installed and updated.
    enum Moment: String, Codable { case feature, beforeRelease = "before-release", release }
    var id: String
    var name: String
    var what: String?            // ≤ 60 characters, on its row: "Open, click, take pictures"
    var repo: String?            // the repo it is built from; nil = the session's
    var paths: [String]?         // folders of the repo that are this part
    var product: String?         // steerify.json → products: what it ships with
    var how: String              // exact commands to build and start it on a clean Mac
    var steps: [String]?         // the standard steps, when the session sends none
    var needs: [String]?         // what mac-mini needs once: Xcode, a .env, a test login (never the secret itself)
    var place: Place
    var when: Moment
    var film: Bool?
    var byUser: Bool?            // you picked the Mac: Claude writing the plan again leaves it
}

struct TestPlan: Codable, Hashable {
    var parts: [TestPlanPart]

    static func load(_ board: String) -> TestPlan? {
        guard let o = (BoardFiles.json(board, "steerify.json") as? [String: Any])?["testPlan"],
              let d = try? JSONSerialization.data(withJSONObject: o) else { return nil }
        return try? JSONDecoder().decode(TestPlan.self, from: d)
    }

    /// What Claude sends, checked: (plan, nil) or (nil, why not). `had` = the plan before, for the Macs you picked.
    static func from(_ raw: [[String: Any]], had: TestPlan?, repos: [String], products: [String] = []) -> (plan: TestPlan?, why: String?) {
        guard (1...12).contains(raw.count) else { return (nil, "parts: 1 to 12") }
        var out: [TestPlanPart] = []
        for o in raw {
            let name = (o["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let id = o["id"] as? String ?? BoardFiles.slug(name)
            guard !name.isEmpty, name.count <= 24, !id.isEmpty, id == BoardFiles.slug(id) else { return (nil, "every part needs a name (≤ 24 characters) and a slug id") }
            guard !out.contains(where: { $0.id == id }) else { return (nil, "two parts have the id \(id)") }
            guard let place = TestPlanPart.Place(rawValue: o["place"] as? String ?? "") else { return (nil, "\(id): place is testmac or here") }
            guard let when = TestPlanPart.Moment(rawValue: o["when"] as? String ?? "feature") else { return (nil, "\(id): when is feature, before-release or release") }
            let how = (o["how"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !how.isEmpty else { return (nil, "\(id): how is missing (the exact commands to build and start it)") }
            let what = o["what"] as? String
            guard (what ?? "").count <= 60 else { return (nil, "\(id): what is longer than 60 characters") }
            let repo = o["repo"] as? String
            if let r = repo, !repos.contains(r) { return (nil, "\(id): no repo \(r) in steerify.json (\(repos.joined(separator: ", ")))") }
            let steps = o["steps"] as? [String]
            guard (steps ?? []).count <= 12 else { return (nil, "\(id): at most 12 steps") }
            // The released copy and the checks before a release run without a session that knows the steps.
            guard when == .feature || !(steps ?? []).isEmpty else { return (nil, "\(id): a \(when.rawValue) part needs its steps") }
            let product = o["product"] as? String
            if let product, !products.contains(product) { return (nil, "\(id): no product \(product) in steerify.json (\(products.joined(separator: ", ")))") }
            guard when == .feature || product != nil || products.count < 2 else { return (nil, "\(id): which product does it ship with? product: \(products.joined(separator: " | "))") }
            let old = had?.parts.first { $0.id == id && $0.byUser == true }
            out.append(TestPlanPart(id: id, name: name, what: what, repo: repo, paths: o["paths"] as? [String], product: product, how: how, steps: steps, needs: o["needs"] as? [String],
                                    place: old?.place ?? place, when: when, film: o["film"] as? Bool, byUser: old == nil ? nil : true))
        }
        return (TestPlan(parts: out), nil)
    }

    /// The parts to run at `when` for a release of `product` (nil product = the project's only one, or its repo's).
    func parts(_ when: TestPlanPart.Moment, product: String, repo: String?) -> [TestPlanPart] {
        parts.filter { $0.when == when && ($0.product.map { $0 == product } ?? ($0.repo == nil || repo == nil || $0.repo == repo)) }
    }

    var json: Any? { (try? JSONEncoder().encode(self)).flatMap { try? JSONSerialization.jsonObject(with: $0) } }

    var lines: String {
        parts.map { "\($0.id) · \($0.name) · \($0.place == .testmac ? "Test Mac" : "this Mac") · \($0.when.rawValue)" }.joined(separator: "\n")
    }

    /// set_test_plan (MCP).
    static func set(_ a: [String: Any], board: String) -> (String, Bool) {
        guard let raw = a["parts"] as? [[String: Any]] else { return ("parts is required", true) }
        let repos = ProjectStore.read(board)?.repos.map(\.name) ?? []
        let products = ((BoardFiles.json(board, "steerify.json") as? [String: Any])?["products"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        let r = from(raw, had: load(board), repos: repos, products: products)
        guard let plan = r.plan, let v = plan.json else { return (r.why ?? "the plan can't be written", true) }
        let w = JSONFile.edit((board as NSString).appendingPathComponent("steerify.json"), key: "testPlan", value: v)
        if w.1 { return w }
        let kept = plan.parts.filter { $0.byUser == true }.map(\.name)
        return ("test plan saved in steerify.json:\n" + plan.lines + (kept.isEmpty ? "" : "\nThe user picked the Mac for: \(kept.joined(separator: ", ")). Left as it was."), false)
    }
}
