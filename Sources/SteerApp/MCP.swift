import Foundation

/// `Steerify --mcp`: a Model Context Protocol server (JSON-RPC 2.0 over stdio) that Claude Code sessions
/// started by Steerify get automatically. Structured, validated board writes instead of hand-edited JSON,
/// and UI actions (toast, jump to an item, refresh) delivered to the running app via a distributed notification.
enum SteerifyMCP {
    static let uiNotification = Notification.Name("com.frenkfiore.steerify.ui")

    static func run() -> Never {
        let board = ProcessInfo.processInfo.environment["STEERIFY_BOARD"] ?? ""
        while let line = readLine(strippingNewline: true) {
            guard let data = line.data(using: .utf8),
                  let msg = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let id = msg["id"]
            let method = msg["method"] as? String ?? ""
            let params = msg["params"] as? [String: Any] ?? [:]
            if id == nil { continue }                                  // notifications (e.g. initialized): no reply
            var result: Any = [:]
            switch method {
            case "initialize":
                result = ["protocolVersion": params["protocolVersion"] as? String ?? "2024-11-05",
                          "capabilities": ["tools": [:]],
                          "serverInfo": ["name": "steerify", "version": "0.1.0"]]
            case "ping": result = [:]
            case "tools/list": result = ["tools": tools]
            case "tools/call":
                let name = params["name"] as? String ?? ""
                let args = params["arguments"] as? [String: Any] ?? [:]
                let (text, isError) = call(name, args, board: board)
                result = ["content": [["type": "text", "text": text]], "isError": isError]
            default:
                reply(["jsonrpc": "2.0", "id": id!, "error": ["code": -32601, "message": "Unknown method \(method)"]]); continue
            }
            reply(["jsonrpc": "2.0", "id": id!, "result": result])
        }
        exit(0)
    }

    private static func reply(_ obj: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: obj), let s = String(data: d, encoding: .utf8) else { return }
        FileHandle.standardOutput.write((s + "\n").data(using: .utf8)!)
    }

    // MARK: Tools

    private static func schema(_ props: [String: [String: Any]], _ required: [String] = []) -> [String: Any] {
        ["type": "object", "properties": props, "required": required]
    }
    private static let str: [String: Any] = ["type": "string"]

    static let tools: [[String: Any]] = [
        ["name": "set_project",
         "description": "First setup (fast, ≤ 20 s): write what the project is in one call. {goal (one line: what it is and for whom), areas: [{key (short slug, e.g. web), name (e.g. Web app), repo (the repo folder name it lives in)}] (one per real part; [] for an empty folder)}. Replaces goal and areas in board.json; the app shows them at once on What first?.",
         "inputSchema": schema(["goal": str, "areas": ["type": "array", "items": ["type": "object"]]], ["goal"])],
        ["name": "board_summary",
         "description": "What the Steerify board of this project says now: items to test, refines/brokens with notes, open choices, roadmap items in progress or waiting on the user. Read this before choosing what to do.",
         "inputSchema": schema([:])],
        ["name": "get_item",
         "description": "One board item with the user's verdict, notes, per-test notes and notes pinned on pictures. ref = test:<id> | choice:<id> | req:<id> | track:<slug> (roadmap chapter + items) | reqs:<slug> (requirements chapter) | session:<id> (a Claude session: what it worked on, where its conversation is). A pasted \"Steerify chapter / session …\" reference has the ref on its second line.",
         "inputSchema": schema(["ref": str], ["ref"])],
        ["name": "deliver",
         "description": "Put finished, tested work on the To test tab (same fields as deliver.mjs: id, title, area, status, kind (design = a mockup to approve, OK builds it | local = on the Mac / local server, OK sends it to the release | stage | prod = testable only once released: waits for the release, then comes back to To test), what, tested[], howTo[], tests[{label,url,check,img,focus?,result?}] (two tests per feature: at least one local test now and one with when: \"prod\" — the live address and what to check once released; it stays locked until the item is live, then comes back to To test; no prod test possible → noProd: \"<why>\"), shots[{img,caption,focus?}], issues[], repos[], road: <exact roadmap item text> or a list, choices: [ids of the choices this builds], reqs: [ids of the requirements this delivery meets], notesDone: [one line per note of the version before (get_item → user_notes order: card, tests, pinned), what you did, ≤ 8 words]). Always set road so Steerify can mark the roadmap when the user approves, choices when you built a choice (it then stops offering Build my pick), and reqs so the user's OK marks those requirements built. Same id = new version, and a version 2+ needs why: \"note\" (the user's note or verdict) | \"bug\" (found after delivering) | \"scope\" (more added) | \"live\" (released); deliver refuses it without. what = 2–4 bullet lines (\"- Export button on Orders\\n- Uses your filters\"), each ≤ 6 words, no prose. Pictures full size and on the feature: crop each test picture to the feature at 2× (Retina), or give focus: [x,y,w,h] 0–1; never a whole window. An automated test run is never a screenshot of a terminal: give the test result: {cmd, passed, failed, skipped?, seconds?, before?: {passed, failed, error}, suites: [{name, passed, failed}]} with the real numbers and no img; Steerify draws it. Tests short and visual.",
         "inputSchema": schema(["item": ["type": "object"]], ["item"])],
        ["name": "ask_choice",
         "description": "Add a choice for the user to board.json decisions: {id, areas[], tags[], title, why, options:[{id,label,rec,points[],mock|shot|proto}]} with 2–4 options and exactly one rec:true. For UI choices use proto: a live prototype built with the project kit, \"protos/<choice id>.html?v=<A|B|C>\" (see kit/README.md in the board). For how something works (a flow, a pipeline, who does what) give each option a `scheme` instead of a mock: {title?, nodes: [{id, label (≤ 26 chars), sub? (≤ 34), who: you|mac|claude|board|user|phone|server|other, tag?}], edges: [[from, to, label?]], key?: the node the decision is about, note?: one line (≤ 110)}, and optionally the decision's `schemeToday` (how it works now); Steerify draws them all in one standard look (live, notes on the boxes). Every option needs pros and cons: `pros: [...]`, `cons: [...]` (short, ≤ 6 words each; shown ✓ green / ✕ red on Mac and iPhone), plus `points` for anything neutral. When one part of an option's picture or prototype is what decides, give the option `focus: [x, y, w, h]` (0–1 of the 16:10 screen) and `focusLabel` (≤ 6 words): the card zooms on it, the live view frames it. Keep building what does not depend on it.",
         "inputSchema": schema(["decision": ["type": "object"]], ["decision"])],
        ["name": "ask_deck",
         "description": "Put several topics of one feature or concept on the board as ONE deck: a presentation the user picks inside, page by page, then reviews and sends once. Use it instead of 3+ separate ask_choice calls for one feature. {deck: {id, title, why? (one line), pages: [{topic (short name, ≤ 24 chars; consecutive pages of one topic are grouped and counted together), id? (default <deck id>-<n>), title, why, options: [...]}]}} with 2–12 pages. Every page follows the choice standard (2–4 options, exactly one rec: true, pros and cons on each option) and every option is proposed with a visual shown full screen: `proto` (a UI mockup built with the board's kit, protos/<page id>.html?v=A), `scheme` (a logic scheme: {nodes, edges, key?, note?}, as in ask_choice) or `shot` (a real example picture). No `simple` pages and no text-only mocks in a deck: a yes/no question is its own ask_choice. Same deck id = a revision (pages keep their picks when their id stays). Nothing reaches you while the user is picking: you hear the whole set once, after Review → Send; read it with get_item deck:<id>.",
         "inputSchema": schema(["deck": ["type": "object"]], ["deck"])],
        ["name": "set_roadmap_status",
         "description": "Set the status of a roadmap item (todo | wip | review | done | you). item = exact text or its slug. Mark done only with evidence (approved delivery, commit, deploy).",
         "inputSchema": schema(["item": str, "status": ["type": "string", "enum": ["todo", "wip", "review", "done", "you"]]], ["item", "status"])],
        ["name": "set_roadmap_kind",
         "description": "Say what a key result is for: core (the chapter's objective is met when every core key result is done) or an extra that never holds the chapter back: test | tutorial | enhancement | later (an idea, not promised). item = exact text or its slug; kind \"\" = clear (Steerify guesses from the words). proposed: true = a draft the user keeps or undoes on the chapter (use it when tagging an existing chapter, intent tag).",
         "inputSchema": schema(["item": str, "kind": ["type": "string", "enum": ["core", "test", "tutorial", "enhancement", "later", ""]], "proposed": ["type": "boolean"]], ["item", "kind"])],
        ["name": "set_focus",
         "description": "Chapters in focus (up to 3, in order): Steerify lists them first on the Roadmap, filters every tab to them (★ Focus), pins their sessions and groups them first on Ready and Release. {chapter (exact name), on (true = add, false = take off), position? (1–3, default: last)}. Only when the user asks for it.",
         "inputSchema": schema(["chapter": str, "on": ["type": "boolean"], "position": ["type": "integer"]], ["chapter", "on"])],
        ["name": "set_requirement_status",
         "description": "Set a requirement's status in board.json after checking the code: built (verified in the code, with evidence) | proposed | question. Never use it to answer for the user; their verdicts live in decisions.json.",
         "inputSchema": schema(["id": str, "status": ["type": "string", "enum": ["built", "proposed", "question"]], "evidence": str], ["id", "status"])],
        ["name": "set_release_config",
         "description": "Write this project's release setup into steerify.json: {repos:{<repo>:{branch, deploy?, liveCheck?}}, notes?}. The Release tab updates at once.",
         "inputSchema": schema(["release": ["type": "object"]], ["release"])],
        ["name": "set_environments",
         "description": "Save where this project is tested into steerify.json: environments = [{name, url, area?, note?}] (e.g. {name:\"platform\", url:\"https://platform.example.com\", area:\"platform\"}, {name:\"local\", url:\"http://localhost:5173\"}). To test links must start with one of these; deliver refuses a project host that is not listed. Only save addresses you found in the code / deploy config or the user gave you.",
         "inputSchema": schema(["environments": ["type": "array", "items": ["type": "object"]]], ["environments"])],
        ["name": "add_roadmap_item",
         "description": "Add a key result to a roadmap chapter: {chapter (exact name), text, status? (todo), kind? (core | test | tutorial | enhancement | later: core = needed for the objective, the rest are extras), area?, request? (request id it comes from), for? (the feature chapter a fix belongs to), create? (true: create the chapter if missing)}. Fixes and small refinements go to the rolling chapter \"Fixes & refinements\".",
         "inputSchema": schema(["chapter": str, "text": str, "status": str, "kind": str, "area": str, "request": str, "for": str, "create": ["type": "boolean"]], ["chapter", "text"])],
        ["name": "add_chapter",
         "description": "Draft a new roadmap chapter for a feature request: {name, area, objective (one line), items: [key result texts, or {text, kind}: kind = core (needed for the objective) | test | tutorial | enhancement | later; untagged items are guessed from their words], requirements?: [{id, text}], request? (request id)}. It lands as a DRAFT: the user approves it (Add to roadmap) or discards it in Steerify. Open questions go on the board with ask_choice.",
         "inputSchema": schema(["name": str, "area": str, "objective": str, "items": ["type": "array"],
                                "requirements": ["type": "array", "items": ["type": "object"]], "request": str], ["name", "items"])],
        ["name": "update_request",
         "description": "Record what a request became: {id, status (working | done | needs-you | discarded), became? [board refs: road:<slug>, track:<slug>, choice:<id>, test:<id>], note? (one line), kind? (fix | refine | feature | task | question: set it when the filed kind was wrong; Steerify learns from it), answer? (only for a request from the project's users, i.e. the brief says \"Filed from: the project's feedback form\": the reply to that person or agent, plain text, their language, 1–6 short lines, no internal detail, no file paths. It is a DRAFT: the user edits and sends it from Steerify, then it is emailed and shown on their follow page), public? (only for a bug from the project's users: its title on the public roadmap's Known issues, ≤ 10 words, product words only: no client, person, file or internal name; by default the fix's key result text is shown; \"\" = keep it off the public page), name? (only at intake, once: the session's name when the one it has does not say what it is about, e.g. after a vague \"fix this\" with a screenshot: 2–3 words, English, the thing not the sentence, ≤ 28 characters, never New / Fix / Update. A name the user typed stays)}. Keeps the request history in Steerify honest.",
         "inputSchema": schema(["id": str, "status": str, "became": ["type": "array", "items": ["type": "string"]], "note": str, "kind": str, "answer": str, "public": str, "name": str], ["id"])],
        ["name": "move_request",
         "description": "Move a request to the paired project it is really about (e.g. a note on Steerify's own screens filed while another project was open): {id, project (its name or id, e.g. \"Steerify\"), note? (one line: why)}. The request and its screenshots land on that project's Ready → New requests, filed; here it is closed as moved. Build nothing for it in this session.",
         "inputSchema": schema(["id": str, "project": str, "note": str], ["id", "project"])],
        ["name": "add_request",
         "description": "File a request on the board for the user to start later, e.g. what came out of a discussion: {text (what is asked, in the user's words), kind (fix | refine | feature | task | question), chapter? (exact name of the feature chapter it is about), area?, from? (the board ref it came from: task:<id>, test:<id>, choice:<id>, road:<slug>)}. It lands on Ready → New requests (filed, no session): the user starts or discards it. A fix / refine also gets its key result in \"Fixes & refinements\" now. Don't file what you are about to do yourself in this session.",
         "inputSchema": schema(["text": str, "kind": str, "chapter": str, "area": str, "from": str], ["text"])],
        ["name": "add_task",
         "description": "Put a task on the Tasks tab: work Claude DOES for the user with existing tools and standards (a tutorial from the SOP, a data collection, a report), never code. {id? (slug), title, outcome (what done looks like, concrete: what file / where / how many), checks: [how to tell the result is right, 2–5 short lines], sop? (the standard, skill or doc it follows), brief? (anything else), every? (\"mon 08:00\", \"mon,thu 09:30\", \"weekdays 08:00\", \"daily 07:00\"; omit = once), maxMinutes? (default 120: no result by then = No result), area?, request? (request id), runNow? (true: this session runs it now; you get the run id)}. Same id = update the task. Steerify starts scheduled runs itself and watches each run for a result.",
         "inputSchema": schema(["id": str, "title": str, "outcome": str, "checks": ["type": "array", "items": ["type": "string"]], "sop": str, "brief": str,
                                "every": str, "maxMinutes": ["type": "integer"], "area": str, "request": str, "runNow": ["type": "boolean"]], ["title", "outcome"])],
        ["name": "finish_task",
         "description": "Hand in the result of a task run (the only way a run ends well). {run? (run id from the brief) or task (task id: closes its running run), summary (1–2 lines: what you produced), files: [paths relative to the board, absolute paths or URLs to open the result], counts?: {name: number} (records, pages, …), checks: [{text, ok}] (every check of the task, honestly), failed? (true: you could not reach the outcome; say why in summary), report (the standard report Steerify draws, keep text minimal: {headline (≤ 10 words: what you got), kpis: [{value, label}] 2–4 big numbers, steps: [{text (2–3 words), n (a count: \"244 · 60 d\"), done (false = still pending)}] 3–6 = what was done, rows?: {title (what the bars measure), ref? (what the reference mark is, e.g. \"competitor avg\"), items: [{name, value (number), ref? (number), show? (\"56 · 0.6×\"), tag (2–3 words)}]} one per item, points: [≤ 3 bullets, ≤ 8 words each], details? (the full file, shown folded; default files[0])})}. The run goes to To check on the Tasks tab; the user says OK or Redo.",
         "inputSchema": schema(["run": str, "task": str, "summary": str, "files": ["type": "array", "items": ["type": "string"]], "counts": ["type": "object"],
                                "checks": ["type": "array", "items": ["type": "object"]], "failed": ["type": "boolean"], "report": ["type": "object"]], ["summary"])],
        ["name": "feedback_setup",
         "description": "The Feedback standard (standards/feedback/INSTALL.md in the steerify skill): {title?} registers this project's feedback inbox once (secret in the Keychain, steerify.json → feedback); {brand?: {name, logo (path in the board folder or https), home, bg, card, card2, line, ink, mute, accent, accentInk, font, heading}} gives the form, widget and roadmap page the product's look; {areas?, hide?} picks the public chapters. Safe to call again. Returns the form, roadmap, widget snippet and the endpoint for agents.",
         "inputSchema": schema(["title": str, "brand": ["type": "object"], "areas": ["type": "array", "items": str], "hide": ["type": "array", "items": str]])],
        ["name": "notify",
         "description": "Tell the user in the Steerify window (a toast), optionally jumping to an item. Use after delivering, when a choice is waiting, or when you need them.",
         "inputSchema": schema(["message": str, "ref": str], ["message"])],
        ["name": "set_test_plan",
         "description": "The Test Mac standard (standards/test-mac/INSTALL.md in the steerify skill): what this project tests, on which Mac and when, saved in steerify.json → testPlan. {parts: [{id (slug), name (≤ 24 characters), what? (≤ 60: \"Open, click, take pictures\"), repo? (name in steerify.json), paths? (folders that are this part), product? (id in steerify.json → products it ships with; required for before-release and release when there are several), how (exact commands to build and start it on a clean Mac), steps? (the standard steps; required for before-release and release), needs? (what the Test Mac needs once: Xcode, a .env, a test login; name it, never the secret), place: testmac | here, when: feature (with every feature that touches it) | before-release (when the user ships) | release (the released copy: install, update), film?}]} 1–12 parts, the whole plan every time. A Mac the user picked for a part stays.",
         "inputSchema": schema(["parts": ["type": "array", "items": ["type": "object"]]], ["parts"])],
        ["name": "test_on_mac",
         "description": "Send a test that opens windows, clicks, takes screenshots or films to the user's Test Mac, so nothing opens over their work. {title (what is tested, ≤ 6 words), part? (a part of the project's test plan, steerify.json → testPlan: its how, repo and standard steps are used when you leave them out), steps: [\"Open a todo\", …] (2–8, what to do and what should be seen, in order), how (how to build and start it: exact commands, test data, a login that is NOT secret; not needed with part), film? (true = record the screen), files? (uncommitted files of this feature to include; everything else must be committed)}. Steerify merges your feature with the others being tested in the project's testing branch, pushes it and Claude on the Test Mac runs the steps there. Returns at once: carry on with something else or end the turn; the result (result.json + one picture per step) is typed into this session when it is done. If it answers that there is no Test Mac, test here in the background, never with a window in front.",
         "inputSchema": schema(["title": str, "part": str, "steps": ["type": "array", "items": str], "how": str, "film": ["type": "boolean"], "files": ["type": "array", "items": str]], ["title"])],
        ["name": "add_mockup",
         "description": "Host a feature's mockup in Steerify (shown on its chapter, opens full size like an artifact; the user pins notes and says Looks right). Write the screens first in the board folder: mockups/<id>/v<N>/<n>-<name>.html built with the project kit (../../../kit/…, one <section> or a whole screen, realistic data), or pictures. {id (slug), title, chapter (exact chapter name), road? (key result text), note? (what changed in this version), themes? ([\"dark\",\"light\"] if the screens follow prefers-color-scheme), screens: [{file (relative to mockups/<id>/) | proto (relative to the board, e.g. protos/x.html?v=A), caption (≤ 8 words), device? (desktop | phone), focus? ([x, y, w, h] 0–1: the key part to check and decide on; the viewer frames it, dims the rest and can zoom on it, the chapter strip shows it cropped), focusLabel? (what to check there, ≤ 6 words)}]}. Give a focus whenever one part of the screen is what the decision is about. Same id = a new version (v1 stays for comparison). Read the user's notes with get_item mockup:<id>.",
         "inputSchema": schema(["id": str, "title": str, "chapter": str, "road": str, "note": str, "themes": ["type": "array", "items": str], "screens": ["type": "array", "items": ["type": "object"]]], ["id", "title", "chapter", "screens"])],
    ]

    /// Soft checks on a task report: Steerify draws it either way, but tells Claude what breaks the standard.
    static func reportTips(_ r: Any?, failed: Bool) -> [String] {
        guard !failed else { return [] }
        guard let r = r as? [String: Any] else { return ["no report: add report {headline, kpis, steps, rows, points} so the result reads at a glance"] }
        var t: [String] = []
        let words = { (s: String) in s.split(whereSeparator: { $0 == " " }).count }
        if let h = r["headline"] as? String { if words(h) > 12 { t.append("headline has \(words(h)) words: keep it ≤ 10") } } else { t.append("headline is missing") }
        let k = (r["kpis"] as? [Any])?.count ?? 0
        if k < 2 || k > 4 { t.append("kpis: \(k), use 2–4") }
        let st = (r["steps"] as? [Any])?.count ?? 0
        if st < 2 || st > 6 { t.append("steps: \(st), use 3–6") }
        let p = r["points"] as? [String] ?? []
        if p.count > 3 { t.append("points: \(p.count), max 3 (only the first 3 are shown)") }
        for x in p where words(x) > 10 { t.append("point too long (\(words(x)) words): \"\(x.prefix(40))…\"") }
        return t
    }

    static func call(_ name: String, _ a: [String: Any], board: String) -> (String, Bool) {
        guard !board.isEmpty, FileManager.default.fileExists(atPath: board) else {
            return ("No board: this session was not started by Steerify (STEERIFY_BOARD is not set).", true)
        }
        switch name {
        case "board_summary": return (summary(board), false)
        case "set_project":
            let goal = (a["goal"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !goal.isEmpty else { return ("goal is required (one line)", true) }
            let path = (board as NSString).appendingPathComponent("board.json")
            if !FileManager.default.fileExists(atPath: path) { try? Data("{}\n".utf8).write(to: URL(fileURLWithPath: path)) }
            var areas: [String: Any] = [:]
            for x in a["areas"] as? [[String: Any]] ?? [] {
                let name = (x["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
                let key = BoardFiles.slug((x["key"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? name).lowercased()
                guard !key.isEmpty, !name.isEmpty else { continue }
                var v: [String: Any] = ["name": name]
                if let r = x["repo"] as? String, !r.isEmpty { v["repo"] = r }
                areas[key] = v
            }
            if a["areas"] != nil {
                let r = JSONFile.edit(path, key: "areas", value: areas)
                if r.1 { return r }
            }
            let r = JSONFile.edit(path, key: "goal", value: goal)
            if r.1 { return r }
            ui(["action": "refresh", "board": board])
            return ("goal + \(areas.count) area\(areas.count == 1 ? "" : "s") saved. Setup is done: stop here with one short line.", false)
        case "get_item":
            guard let ref = a["ref"] as? String else { return ("ref is required", true) }
            return getItem(ref, board)
        case "deliver":
            guard var item = a["item"] as? [String: Any] else { return ("item is required", true) }
            // A re-delivery by id (status → live, keepVerdict) keeps what the previous version said.
            if let prev = deliveredItem(board, id: item["id"] as? String) {
                for k in ["title", "area", "what"] where (item[k] as? String ?? "").isEmpty { if let v = prev[k] { item[k] = v } }
            }
            // Areas are spelled many ways ("Mac app", "mac", "iPhone"): resolve to the board's key, or say which ones exist.
            switch resolveArea(item["area"] as? String, board: board) {
            case .success(let k): if let k { item["area"] = k }
            case .failure(let e): return (e.message, true)
            }
            // Board-relative links (protos/x.html?v=B, img/…) open from the board folder.
            if var tl = item["tests"] as? [[String: Any]] {
                for i in tl.indices { if let u = tl[i]["url"] as? String, let abs = boardFileURL(u, board: board) { tl[i]["url"] = abs } }
                item["tests"] = tl
            }
            // Test links go to the project's own environments only (steerify.json), never a guessed host.
            let envs = TestEnvs.load(board), testList = item["tests"] as? [[String: Any]] ?? []
            var wrong = TestEnvs.problems(tests: testList, area: item["area"] as? String, envs: envs)
            // The Test it button opens the exact thing under test: no home pages, no bare app links.
            for (i, t) in testList.enumerated() {
                if let u = t["url"] as? String, let why = TestEnvs.generic(u, envs: envs) {
                    wrong.append("test \(i + 1): \(u) opens \(why). Link the exact page / record / item to test "
                                 + "(e.g. …/image/<id>, steerify://open?project=<p>&item=test:<id>), or leave url out if the picture is the test")
                }
            }
            // A Lab case link needs its case in this board (cases/<id>/case.json), else the button opens nothing.
            for (i, t) in testList.enumerated() {
                guard let u = t["url"] as? String, let c = URLComponents(string: u), c.scheme == "steerify", c.host == "case" else { continue }
                let cid = c.queryItems?.first { $0.name == "id" }?.value ?? ""
                if TestLab.load(board: board, id: cid) == nil {
                    wrong.append("test \(i + 1): no case \"\(cid)\" in this board. Write cases/\(cid)/case.json ({title, item}) and cases/\(cid)/board/ (the Lab's board files) first")
                }
            }
            // A test run is drawn from its numbers: wrong ones are sent back, not drawn.
            for (i, t) in testList.enumerated() {
                if let res = t["result"], !(res is NSNull), let why = TestRun.problem(res) { return ("Not delivered: test \(i + 1): \(why)", true) }
            }
            let reach = TestEnvs.reach(tests: testList)
            wrong += reach.broken
            if !wrong.isEmpty {
                return ("Not delivered: wrong test link\(wrong.count == 1 ? "" : "s"). Fix the url and deliver again with the same id:\n"
                        + wrong.map { "- " + $0 }.joined(separator: "\n")
                        + "\nThis project's environments: " + TestEnvs.describe(envs), true)
            }
            // A new version says why, so the weekly review can name what causes second versions.
            if let prev = deliveredItem(board, id: item["id"] as? String), item["keepVerdict"] == nil,
               !ShipItem.whyNames.keys.contains(item["why"] as? String ?? "") {
                return ("Not delivered: this is v\((prev["version"] as? Int ?? 1) + 1) of \(item["id"] as? String ?? "the item"). Say why with why: "
                        + "\"note\" (the user's note or verdict) | \"bug\" (you found it after delivering) | \"scope\" (more was added) | \"live\" (released), and deliver again.", true)
            }
            var r = node(board, "deliver.mjs", [jsonString(item)])
            // Two tests per feature: a local test now and a prod test once live (or a word on why not).
            if !r.1, ["local", "mac", nil].contains((item["kind"] as? String)?.lowercased()), item["keepVerdict"] == nil,
               !testList.contains(where: { ["prod", "production", "live"].contains((($0["when"] ?? $0["stage"]) as? String ?? "").lowercased()) }),
               (item["noProd"] as? String ?? "").isEmpty {
                r.0 += "\n\nNo prod test: a feature gets a local test now and a prod test once live (a test with when: \"prod\", the live address, what to check). Add one and deliver again with the same id, or say why not with noProd: \"<one line>\"."
            }
            if !r.1, !reach.down.isEmpty {
                r.0 += "\n\nThese test links did not answer just now (server stopped?). Start it, or the user's Test it button will not work:\n"
                    + reach.down.map { "- " + $0 }.joined(separator: "\n")
            }
            let unchecked = envs.isEmpty ? TestEnvs.unchecked(tests: testList) : []
            if !r.1, !unchecked.isEmpty {
                r.0 += "\n\nThis project has no environments in steerify.json, so the links (\(unchecked.joined(separator: ", "))) were not checked. "
                    + "If you are not sure they are the right addresses, ask the user (ask_choice); then save them with set_environments."
            }
            // Picture check (local, no tokens): tell Claude now, not the user after a wasted test.
            let tests = (item["tests"] as? [[String: Any]] ?? []).map { (label: $0["label"] as? String ?? "", img: $0["img"] as? String) }
            let shots = (item["shots"] as? [[String: Any]] ?? []).compactMap { $0["img"] as? String }
            let focused = Set(((item["tests"] as? [[String: Any]] ?? []) + (item["shots"] as? [[String: Any]] ?? []))
                .filter { $0["focus"] != nil }.compactMap { $0["img"] as? String })
            let runs = Set(testList.indices.filter { TestRun(testList[$0]["result"]) != nil })
            let issues = ShotCheck.basic(dir: board, shots: shots, tests: tests, focused: focused, runs: runs)
            guard !r.1, !issues.isEmpty else { return r }
            return (r.0 + "\n\nPicture check found \(issues.count) problem(s), fix them and deliver again with the same id:\n"
                    + issues.map { "- " + ($0.test.map { "test \($0 + 1)" } ?? "screenshot") + ($0.img.map { " (\($0))" } ?? "") + ": " + $0.problem }.joined(separator: "\n"), false)
        case "ask_choice":
            guard var d = a["decision"] as? [String: Any], d["id"] != nil, d["title"] != nil,
                  let opts = d["options"] as? [[String: Any]], (2...4).contains(opts.count) else {
                return ("decision needs id, title and 2–4 options", true)
            }
            guard opts.filter({ $0["rec"] as? Bool == true }).count == 1 else { return ("exactly one option needs rec: true", true) }
            if let problems = prepareChoice(&d, board: board) { return (problems, true) }
            let r = editBoard(board, """
                const d = \(jsonString(d)); d.added = d.added || new Date().toISOString().slice(0,10);
                const from = \(jsonString(ProcessInfo.processInfo.environment["STEERIFY_ITEM"] ?? ""));
                if (!d.from && from && !b.decisions.some(x => x.id === d.id)) d.from = from;   // the item / request that asked it: its sibling choices are built together
                const i = b.decisions.findIndex(x => x.id === d.id);
                if (i >= 0 && !d.from) {   // a revision keeps where the choice came from
                  const old = b.decisions[i], m = (old.why || '').match(/\\br\\d{6}-\\d{6}\\b/);
                  if (old.from) d.from = old.from; else if (m) d.from = 'request:' + m[0];
                }
                if (i >= 0 && b.decisions[i].deck) { d.deck = b.decisions[i].deck; d.topic = b.decisions[i].topic }   // a deck page revised alone stays in its deck
                if (i >= 0) { d.revisedAt = new Date().toISOString(); b.decisions[i] = d } else b.decisions.push(d);
                out = (i >= 0 ? 'revised ' : 'added ') + d.id;
                """)
            if !r.1 { ui(["action": "focus", "ref": "choice:\(d["id"]!)", "message": "New choice: \(d["title"]!)", "board": board]) }
            return r
        case "ask_deck":
            guard let deck = a["deck"] as? [String: Any], let id = deck["id"] as? String, !id.isEmpty, let title = deck["title"] as? String, !title.isEmpty,
                  let rawPages = deck["pages"] as? [[String: Any]] else { return ("deck needs id, title and pages", true) }
            guard (2...12).contains(rawPages.count) else { return ("a deck has 2–12 pages (has \(rawPages.count)); a single question is ask_choice", true) }
            let existing = (BoardFiles.json(board, "board.json") as? [String: Any])?["decisions"] as? [[String: Any]] ?? []
            var pages: [[String: Any]] = [], errs: [String] = [], ids = Set<String>(), topics: [String] = []
            for (i, raw) in rawPages.enumerated() {
                var p = raw
                let w = "page \(i + 1)"
                let pid = (p["id"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "\(id)-\(i + 1)"
                p["id"] = pid
                let topic = (p["topic"] as? String ?? "").trimmingCharacters(in: .whitespaces)
                if topic.isEmpty { errs.append("\(w): needs a topic (the group it is counted in)") }
                else if topic.count > 24 { errs.append("\(w): topic too long (\(topic.count) > 24)") }
                else if topics.last != topic { if topics.contains(topic) { errs.append("\(w): topic \"\(topic)\" comes back after another topic: keep a topic's pages together") }; topics.append(topic) }
                if !ids.insert(pid).inserted { errs.append("\(w): page id \(pid) twice") }
                if let e = existing.first(where: { $0["id"] as? String == pid }), e["deck"] as? String != id { errs.append("\(w): id \(pid) is already a choice on the board") }
                guard (p["title"] as? String)?.isEmpty == false, let opts = p["options"] as? [[String: Any]], (2...4).contains(opts.count) else {
                    errs.append("\(w): needs title and 2–4 options"); continue
                }
                if opts.filter({ $0["rec"] as? Bool == true }).count != 1 { errs.append("\(w): exactly one option needs rec: true") }
                // Every option is proposed with a visual, shown full screen: a UI mockup, a logic scheme or a real picture.
                if p["simple"] as? Bool == true { errs.append("\(w): no simple pages in a deck (a yes/no question is its own ask_choice)") }
                for o in opts where !(o["proto"] is String) && !(o["scheme"] is [String: Any]) && !(o["shot"] is String) {
                    errs.append("\(w), option \(o["id"] ?? "?"): no visual. Give it a proto (UI mockup), a scheme (logic scheme) or a shot (picture)")
                }
                p["simple"] = nil; p["deck"] = id; p["topic"] = topic
                pages.append(p)
            }
            if !errs.isEmpty { return ("Deck not added:\n- " + errs.joined(separator: "\n- "), true) }
            // Each page meets the choice standard (pros and cons, the scheme standard, pictures that exist). Nothing is
            // written before every page passes, except the scheme pages of the pages that did (rewritten on the retry).
            for i in pages.indices {
                if let problems = prepareChoice(&pages[i], board: board) { return ("Deck not added, page \(i + 1) (\(pages[i]["id"] ?? "")): " + problems, true) }
            }
            var entry: [String: Any] = ["id": id, "title": title]
            if let why = deck["why"] as? String, !why.isEmpty { entry["why"] = why }
            let r = editBoard(board, """
                const deck = \(jsonString(entry)), pages = \(jsonString(pages)), now = new Date().toISOString(), day = now.slice(0,10);
                const from = \(jsonString(ProcessInfo.processInfo.environment["STEERIFY_ITEM"] ?? ""));
                b.decks = b.decks || []; b.decisions = b.decisions || [];
                const canon = v => JSON.stringify(v, (k, x) => x && typeof x === 'object' && !Array.isArray(x) ? Object.fromEntries(Object.keys(x).sort().map(n => [n, x[n]])) : x);
                const at = b.decks.findIndex(x => x.id === deck.id), old = at >= 0 ? b.decks[at] : null;
                deck.from = (old && old.from) || from || undefined; deck.added = (old && old.added) || day; if (old) deck.revisedAt = now;
                deck.topics = [];
                for (const p of pages) {
                  const t = deck.topics[deck.topics.length - 1];
                  if (t && t.name === p.topic) t.pages.push(p.id); else deck.topics.push({ name: p.topic, pages: [p.id] });
                }
                const keep = new Set(pages.map(p => p.id));
                b.decisions = b.decisions.filter(x => x.deck !== deck.id || keep.has(x.id));   // pages a revision dropped
                for (const p of pages) {
                  if (deck.from) p.from = deck.from;
                  const i = b.decisions.findIndex(x => x.id === p.id);
                  if (i >= 0) {
                    const same = canon({ ...b.decisions[i], added: 0, revisedAt: 0, from: 0 }) === canon({ ...p, added: 0, revisedAt: 0, from: 0 });
                    p.added = b.decisions[i].added || day;
                    if (same) { if (b.decisions[i].revisedAt) p.revisedAt = b.decisions[i].revisedAt } else p.revisedAt = now;   // an unchanged page keeps its pick
                    b.decisions[i] = p;
                  } else { p.added = day; b.decisions.push(p) }
                }
                if (old) b.decks[at] = deck; else b.decks.push(deck);
                out = (old ? 'revised deck ' : 'added deck ') + deck.id + ': ' + pages.length + ' pages in ' + deck.topics.length + ' topics (' + deck.topics.map(t => t.name + ' ' + t.pages.length).join(', ') + ')';
                """)
            if !r.1 { ui(["action": "focus", "ref": "deck:\(id)", "message": "New deck: \(title)", "board": board]) }
            return r
        case "set_roadmap_status":
            guard let item = a["item"] as? String, let st = a["status"] as? String else { return ("item and status are required", true) }
            return editBoard(board, """
                const want = \(jsonString(item)); const st = \(jsonString(st));
                const slug = s => s.normalize('NFD').replace(/[\\u0300-\\u036f]/g,'').toLowerCase().replace(/[^a-z0-9]+/g,'-').replace(/^-|-$/g,'').slice(0,48);
                let hit = null;
                const near = []; for (const t of b.tracks || []) for (const it of t.items || []) { const a = slug(it[0]), w = slug(want); if (a && w && a !== w && (a.startsWith(w) || w.startsWith(a))) near.push(it[0]) }
                const exact = (b.tracks || []).some(t => (t.items || []).some(it => it[0] === want || slug(it[0]) === slug(want)));
                const target = !exact && near.length === 1 ? near[0] : null;
                for (const t of b.tracks || []) for (const it of t.items || []) if (it[0] === want || slug(it[0]) === slug(want) || it[0] === target) {
                  if (it[1] !== st) { if (!(it[2] && typeof it[2] === 'object')) it[2] = {}; it[2].moved = new Date().toISOString() }
                  it[1] = st; hit = it[0];
                  if (st === 'done') { if (!(it[2] && typeof it[2] === 'object')) it[2] = {}; it[2].doneAt = new Date().toISOString().slice(0,10) }
                  else if (it[2] && typeof it[2] === 'object') { delete it[2].doneAt; if (!Object.keys(it[2]).length) it.length = 2 }
                }
                if (!hit) throw new Error('No roadmap item ' + want);
                out = st + ': ' + hit;
                """)
        case "set_roadmap_kind":
            guard let item = a["item"] as? String, let k = a["kind"] as? String, k.isEmpty || RoadItem.kinds.contains(k) else {
                return ("item and kind (core | test | tutorial | enhancement | later | \"\") are required", true)
            }
            let r = editBoard(board, """
                const want = \(jsonString(item)); const k = \(jsonString(k)); const proposed = \(a["proposed"] as? Bool == true ? "true" : "false");
                const slug = s => s.normalize('NFD').replace(/[\\u0300-\\u036f]/g,'').toLowerCase().replace(/[^a-z0-9]+/g,'-').replace(/^-|-$/g,'').slice(0,48);
                let hit = null;
                const near = []; for (const t of b.tracks || []) for (const it of t.items || []) { const a = slug(it[0]), w = slug(want); if (a && w && a !== w && (a.startsWith(w) || w.startsWith(a))) near.push(it[0]) }
                const exact = (b.tracks || []).some(t => (t.items || []).some(it => it[0] === want || slug(it[0]) === slug(want)));
                const target = !exact && near.length === 1 ? near[0] : null;
                for (const t of b.tracks || []) for (const it of t.items || []) if (it[0] === want || slug(it[0]) === slug(want) || it[0] === target) {
                  if (it.length < 2) it[1] = 'todo';
                  if (k) { if (!(it[2] && typeof it[2] === 'object')) it[2] = {}; it[2].kind = k; if (proposed) it[2].kindProposed = true; else delete it[2].kindProposed }
                  else if (it[2] && typeof it[2] === 'object') { delete it[2].kind; delete it[2].kindProposed; if (!Object.keys(it[2]).length) it.length = 2 }
                  hit = it[0];
                }
                if (!hit) throw new Error('No roadmap item ' + want);
                out = (k || 'guessed') + ': ' + hit;
                """)
            if !r.1 { ui(["action": "refresh", "board": board]) }
            return r
        case "set_focus":
            guard let ch = a["chapter"] as? String, let on = a["on"] as? Bool else { return ("chapter and on are required", true) }
            let pos = (a["position"] as? Int).map { String($0) } ?? "null"
            let r = editBoard(board, """
                const ch = \(jsonString(ch)), on = \(on ? "true" : "false"), pos = \(pos);
                const names = (b.tracks || []).map(t => t.name);
                if (!names.includes(ch)) throw new Error('No chapter ' + ch);
                let f = (Array.isArray(b.focus) ? b.focus : []).filter(n => names.includes(n) && n !== ch);
                if (on) {
                  if (f.length >= 3) throw new Error('3 chapters are in focus already: take one off first');
                  const i = pos ? Math.max(0, Math.min(f.length, pos - 1)) : f.length; f.splice(i, 0, ch);
                }
                if (f.length) b.focus = f; else delete b.focus;
                out = f.length ? 'in focus: ' + f.map((n, i) => (i + 1) + '. ' + n).join(' · ') : 'no chapter in focus';
                """)
            if !r.1 { ui(["action": "refresh", "board": board]) }
            return r
        case "keep_kinds", "undo_kinds":                     // app-only (Keep / Undo on a chapter Claude tagged)
            guard let ch = a["chapter"] as? String else { return ("chapter is required", true) }
            let keep = name == "keep_kinds"
            return editBoard(board, """
                const ch = \(jsonString(ch)), keep = \(keep ? "true" : "false"); let n = 0;
                const t = (b.tracks || []).find(x => x.name === ch); if (!t) throw new Error('No chapter ' + ch);
                for (const it of t.items || []) if (it[2] && typeof it[2] === 'object' && it[2].kindProposed) {
                  delete it[2].kindProposed; if (!keep) delete it[2].kind; n++;
                  if (!Object.keys(it[2]).length) it.length = 2;
                }
                out = (keep ? 'kept ' : 'undid ') + n + ' kinds in ' + ch;
                """)
        case "set_requirement_status":
            guard let id = a["id"] as? String, let st = a["status"] as? String else { return ("id and status are required", true) }
            let ev = a["evidence"] as? String ?? ""
            return editBoard(board, """
                const id = \(jsonString(id)), st = \(jsonString(st)), ev = \(jsonString(ev)); let hit = null;
                for (const g of b.requirements || []) for (const r of g.items || []) if (r.id === id) { r.status = st; if (ev) r.evidence = ev; hit = r.text }
                if (!hit) throw new Error('No requirement ' + id);
                out = st + ': ' + hit;
                """)
        case "set_release_config":
            guard var rel = a["release"] as? [String: Any], rel["repos"] is [String: Any] else { return ("release.repos is required", true) }
            // What the user set in the Release tab stays when Claude writes the setup again without it.
            let had = (BoardFiles.json(board, "steerify.json") as? [String: Any])?["release"] as? [String: Any]
            for k in ["flow", "testing"] where rel[k] == nil { rel[k] = had?[k] }
            let r = JSONFile.edit((board as NSString).appendingPathComponent("steerify.json"), key: "release", value: rel)
            if r.1 { return r }
            ui(["action": "refresh", "message": "Release setup updated", "board": board])
            return ("release setup saved in steerify.json", false)
        case "feedback_setup":
            let r = FeedbackSetup.run(a, board: board)
            if !r.1 { ui(["action": "refresh", "message": "Feedback set up", "board": board]) }
            return r
        case "set_environments":
            guard let envs = a["environments"] as? [[String: Any]],
                  envs.allSatisfy({ ($0["name"] as? String ?? "").isEmpty == false && TestEnvs.host($0["url"] as? String ?? "") != nil }) else {
                return ("environments = [{name, url (http/https), area?, note?}]", true)
            }
            let r = JSONFile.edit((board as NSString).appendingPathComponent("steerify.json"), key: "environments", value: envs)
            if r.1 { return r }
            ui(["action": "refresh", "message": "Test environments updated", "board": board])
            return ("environments saved in steerify.json: " + TestEnvs.describe(TestEnvs.load(board)), false)
        case "add_roadmap_item":
            guard let ch = a["chapter"] as? String, let text = a["text"] as? String, !text.isEmpty else { return ("chapter and text are required", true) }
            var meta: [String: Any] = [:]
            if let r = a["request"] as? String, !r.isEmpty { meta["req"] = r; meta["at"] = String(RequestLog.now().prefix(10)) }
            if let f = a["for"] as? String, !f.isEmpty { meta["for"] = f }
            if let ar = a["area"] as? String, !ar.isEmpty { meta["area"] = ar }
            if let k = a["kind"] as? String, RoadItem.kinds.contains(k) { meta["kind"] = k }
            let r = editBoard(board, """
                const ch = \(jsonString(ch)), text = \(jsonString(text)), st = \(jsonString(a["status"] as? String ?? "todo"));
                const meta = \(jsonString(meta)), create = \(a["create"] as? Bool == true ? "true" : "false"), area = \(jsonString(a["area"] as? String ?? ""));
                b.tracks = b.tracks || [];
                let t = b.tracks.find(x => x.name === ch);
                if (!t) { if (!create) throw new Error('No chapter ' + ch + ' (pass create: true)'); t = { name: ch, area: area || undefined, rolling: true, items: [] }; b.tracks.push(t) }
                if (t.items.some(i => i[0] === text)) throw new Error('Already there: ' + text);
                t.items.push(Object.keys(meta).length ? [text, st, meta] : [text, st]);
                out = 'added to ' + ch + ': ' + text;
                """)
            if !r.1 { ui(["action": "refresh", "board": board]) }
            return r
        case "add_chapter":
            // items: plain texts, or {text, kind} so Claude says which key results are the core.
            let items: [[Any]] = (a["items"] as? [Any] ?? []).compactMap { x in
                if let t = x as? String, !t.isEmpty { return [t, "todo"] }
                guard let o = x as? [String: Any], let t = o["text"] as? String, !t.isEmpty else { return nil }
                if let k = o["kind"] as? String, RoadItem.kinds.contains(k) { return [t, "todo", ["kind": k]] }
                return [t, "todo"]
            }
            guard let name = a["name"] as? String, !name.isEmpty, !items.isEmpty else { return ("name and items are required", true) }
            let reqs = a["requirements"] as? [[String: Any]] ?? []
            let day = String(RequestLog.now().prefix(10))
            let r = editBoard(board, """
                const name = \(jsonString(name)), area = \(jsonString(a["area"] as? String ?? "")), obj = \(jsonString(a["objective"] as? String ?? ""));
                const items = \(jsonString(items)), reqs = \(jsonString(reqs)), req = \(jsonString(a["request"] as? String ?? ""));
                b.tracks = b.tracks || [];
                if (b.tracks.some(t => t.name === name && !t.draft)) throw new Error('Chapter already on the roadmap: ' + name);
                b.tracks = b.tracks.filter(t => t.name !== name);
                const t = { name, area: area || undefined, draft: true, items };
                if (obj) t.objective = obj; if (req) t.request = req;
                b.tracks.push(t);
                if (reqs.length) {
                  b.requirements = (b.requirements || []).filter(g => g.h !== name);
                  b.requirements.push({ area: area || undefined, h: name, draft: true, request: req || undefined,
                    items: reqs.map(r => ({ id: r.id, text: r.text, status: 'proposed', src: 'Claude, \(day)' })) });
                }
                out = 'draft chapter ' + name + ' (' + items.length + ' key results, ' + reqs.length + ' requirements): waiting for the user';
                """)
            if !r.1 {
                ui(["action": "focus", "ref": "track:" + BoardFiles.slug(name), "message": "Chapter draft to approve: \(name)", "board": board])
                return (r.0 + "\n\nMockup rule: if this feature adds or changes a screen or a flow, add a realistic mockup now (add_mockup, chapter = \"\(name)\", the project kit, focus on the key part) so the user approves the look together with the chapter.", false)
            }
            return r
        case "approve_chapter", "discard_chapter":            // app-only (buttons on a draft chapter)
            guard let chName = a["name"] as? String else { return ("name is required", true) }
            let approve = name == "approve_chapter"
            return editBoard(board, """
                const name = \(jsonString(chName)), approve = \(approve ? "true" : "false");
                const t = (b.tracks || []).find(x => x.name === name); if (!t) throw new Error('No chapter ' + name);
                if (approve) {
                  delete t.draft;
                  // Approving a chapter agrees its requirements: nothing is left to confirm one by one.
                  for (const g of b.requirements || []) if (g.h === name) {
                    delete g.draft;
                    for (const r of g.items || []) if (!r.status || r.status === 'proposed') { r.status = 'agreed'; r.evidence = 'chapter approved ' + new Date().toISOString().slice(0, 10) }
                  }
                }
                else { b.tracks = b.tracks.filter(x => x !== t); b.requirements = (b.requirements || []).filter(g => !(g.h === name && g.draft)) }
                out = (approve ? 'approved ' : 'discarded ') + name;
                """)
        case "update_request":
            guard let rawId = a["id"] as? String else { return ("id is required", true) }
            let id = rawId.hasPrefix("request:") ? String(rawId.dropFirst(8)) : rawId
            // The session's name, given once by Claude, who has seen the screenshot (SessionNames.swift).
            var name: String?, nameNote = ""
            if let raw = (a["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
                guard let n = SessionNamer.tidy(raw, least: 1) else {
                    return ("name \"\(raw)\" is not a name: 2–3 words for the thing, ≤ \(SessionNamer.maxLength) characters, no New / Fix / Update, no \"and\", no question. Nothing was saved.", true)
                }
                name = n
            }
            let ok = RequestLog.edit(board, id: id) { r in
                if let n = name {
                    if r["nameBy"] as? String == "claude", let t = r["title"] as? String { name = nil; nameNote = " · it keeps the name you gave it, \"\(t)\"" }
                    else { r["title"] = n; r["nameBy"] = "claude"; nameNote = " · named \"\(n)\"" }
                }
                if let st = a["status"] as? String { r["status"] = st }
                if let bc = a["became"] as? [String] { r["became"] = Array(NSOrderedSet(array: (r["became"] as? [String] ?? []) + bc)) }
                if let n = a["note"] as? String { r["note"] = n }
                // A reply for the person who filed it (feedback form / agent): a draft until the user sends it (Answers.swift).
                if let t = (a["answer"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty, r["reporter"] != nil {
                    r["answerDraft"] = ["text": t, "at": RequestLog.now(), "by": "claude"]
                }
                // The bug's title on the public roadmap (Known issues); "" keeps it off.
                if let pub = a["public"] as? String {
                    let t = pub.trimmingCharacters(in: .whitespacesAndNewlines)
                    if t.isEmpty { r["public"] = false } else { r["public"] = String(t.prefix(140)) }
                }
                // Claude's correction of the kind: the suggestion stays as `guess`, so the triage learns (TriageLessons).
                if let k = (a["kind"] as? String).flatMap(RequestKind.init(rawValue:)), k.rawValue != r["kind"] as? String {
                    if r["guess"] == nil { r["guess"] = r["kind"] }
                    r["kind"] = k.rawValue; r["kindBy"] = "claude"
                }
                r["updated"] = RequestLog.now()
            }
            if !ok { return ("no request \(id)", true) }
            ui(["action": "refresh", "board": board].merging(name.map { ["request": id, "name": $0] } ?? [:]) { a, _ in a })
            return ("request \(id) updated" + nameNote, false)
        case "move_request":
            return moveRequest(a, board: board)
        case "add_request":
            guard let text = (a["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return ("text is required", true) }
            let guess = RequestTriage.classify(text, chapters: [], context: nil, lessons: TriageLessons.load(board)).kind
            let kind = (a["kind"] as? String).flatMap(RequestKind.init(rawValue:)) ?? guess
            let chapter = (a["chapter"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let area = (a["area"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            let from = (a["from"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            var id = RequestLog.newId()
            let taken = Set(RequestLog.raw(board).compactMap { $0["id"] as? String })
            if taken.contains(id) { var n = 2; while taken.contains("\(id)-\(n)") { n += 1 }; id += "-\(n)" }
            var became: [String] = []
            if kind == .fix || kind == .refine {
                let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
                let line = (kind == .fix ? "Fix: " : "") + (first.count > 120 ? String(first.prefix(117)) + "…" : first)
                let r = call("add_roadmap_item", ["chapter": RequestLog.fixesChapter, "text": line, "status": "todo", "area": area ?? "",
                                                  "request": id, "for": chapter ?? "", "create": true], board: board)
                if !r.1 { became.append("road:" + BoardFiles.slug(line)) }
            }
            let ok = RequestLog.edit(board, id: id, create: true) { r in
                r["at"] = RequestLog.now(); r["text"] = text; r["kind"] = kind.rawValue; r["guess"] = guess.rawValue
                r["chapter"] = chapter; r["imgs"] = [String](); r["status"] = "filed"; r["became"] = became; r["area"] = area
                r["client"] = "claude"; r["context"] = from; r["contextTitle"] = from.map { "From a Claude session on " + $0 } ?? "From a Claude session"
            }
            if !ok { return ("could not write requests.json", true) }
            ui(["action": "refresh", "board": board])
            return ("filed request:\(id) (\(kind.rawValue)\(chapter.map { ", " + $0 } ?? "")): it waits on Ready → New requests; the user starts or discards it", false)
        case "add_task":
            guard let title = a["title"] as? String, let outcome = a["outcome"] as? String else { return ("title and outcome are required", true) }
            let id = (a["id"] as? String).flatMap { $0.isEmpty ? nil : BoardFiles.slug($0) } ?? BoardFiles.slug(title)
            if let e = a["every"] as? String, !e.isEmpty, TaskSchedule(e) == nil {
                return ("every: can't read \"\(e)\". Use e.g. \"mon 08:00\", \"mon,thu 09:30\", \"weekdays 08:00\", \"daily 07:00\".", true)
            }
            var existed = false
            let ok = TaskStore.edit(board) { tasks, _ in
                var t: [String: Any] = tasks.first { $0["id"] as? String == id } ?? ["id": id, "created": TaskStore.now()]
                existed = tasks.contains { $0["id"] as? String == id }
                t["title"] = title; t["outcome"] = outcome
                for k in ["checks", "sop", "brief", "every", "maxMinutes", "area", "request"] { if let v = a[k] { t[k] = v } }
                if let i = tasks.firstIndex(where: { $0["id"] as? String == id }) { tasks[i] = t } else { tasks.append(t) }
            }
            if !ok { return ("could not write tasks.json", true) }
            if let rq = a["request"] as? String {
                RequestLog.edit(board, id: rq) { r in r["became"] = Array(NSOrderedSet(array: (r["became"] as? [String] ?? []) + ["task:" + id])) }
            }
            var msg = (existed ? "updated" : "added") + " task:\(id)"
            if let e = a["every"] as? String, let s = TaskSchedule(e) { msg += " (\(s.describe); Steerify starts each run and briefs a fresh session)" }
            if a["runNow"] as? Bool == true {
                let env = ProcessInfo.processInfo.environment
                if let run = TaskStore.addRun(board, task: id, due: nil, late: false, session: env["CLAUDE_CODE_SESSION_ID"], term: env["STEERIFY_SESSION"], note: nil) {
                    msg += ". Run \(run) started in this session: reach the outcome, then finish_task with run \"\(run)\"."
                }
            }
            ui(["action": "refresh", "board": board])
            return (msg, false)
        case "finish_task":
            guard let summary = a["summary"] as? String else { return ("summary is required", true) }
            let (_, runs) = TaskStore.load(board)
            var runId = a["run"] as? String
            if runId == nil, let t = a["task"] as? String {
                runId = runs.first { $0.task == t && $0.status == "running" }?.id
                    ?? TaskStore.addRun(board, task: t, due: nil, late: false, session: ProcessInfo.processInfo.environment["CLAUDE_CODE_SESSION_ID"], term: ProcessInfo.processInfo.environment["STEERIFY_SESSION"], note: nil)
            }
            if let r = runId, !TaskStore.raw(board).runs.contains(where: { $0["id"] as? String == r }),
               let t = r.split(separator: "@").first.map(String.init), TaskStore.raw(board).tasks.contains(where: { $0["id"] as? String == t }) {
                runId = runs.first { $0.task == t && $0.status == "running" }?.id
                    ?? TaskStore.addRun(board, task: t, due: nil, late: false, session: ProcessInfo.processInfo.environment["CLAUDE_CODE_SESSION_ID"], term: ProcessInfo.processInfo.environment["STEERIFY_SESSION"], note: nil)
            }
            guard let rid = runId, TaskStore.raw(board).runs.contains(where: { $0["id"] as? String == rid }) else {
                return ("no such run; pass run (from your brief) or task", true)
            }
            var result: [String: Any] = ["summary": summary]
            for k in ["files", "counts", "checks", "report"] { if let v = a[k] { result[k] = v } }
            let failed = a["failed"] as? Bool == true
            TaskStore.setRun(board, id: rid) { r in
                r["status"] = failed ? "noresult" : "done"; r["finished"] = TaskStore.now(); r["result"] = result
                if failed { r["why"] = "Claude couldn't reach the outcome" }
                // The conversation that did the run, so Session on its card can reopen it later (choice talk-about-run).
                if r["session"] == nil, let c = ProcessInfo.processInfo.environment["CLAUDE_CODE_SESSION_ID"], !c.isEmpty { r["session"] = c }
            }
            let bad = (a["checks"] as? [[String: Any]] ?? []).filter { $0["ok"] as? Bool != true }.count
            let task = TaskStore.load(board).runs.first { $0.id == rid }?.task ?? ""
            ui(["action": "notify", "board": board, "ref": "task:" + task,
                "message": failed ? "Task result: couldn't reach the outcome" : "Task result to check" + (bad > 0 ? " · \(bad) check\(bad == 1 ? "" : "s") failed" : "")])
            var msg = "run \(rid) handed in: it is on the Tasks tab, To check. Say in the chat what you produced and where."
            let tips = reportTips(a["report"], failed: failed)
            if !tips.isEmpty { msg += "\n\nReport standard (fix with finish_task again, same run):\n" + tips.map { "- " + $0 }.joined(separator: "\n") }
            return (msg, false)
        case "set_test_plan":
            let r = TestPlan.set(a, board: board)
            if !r.1 { ui(["action": "refresh", "message": "Test plan updated", "board": board]) }
            return r
        case "test_on_mac":
            return testOnMac(a, board: board)
        case "add_mockup":
            return addMockup(a, board: board)
        case "notify":
            guard let m = a["message"] as? String else { return ("message is required", true) }
            var info: [String: String] = ["action": "notify", "message": m, "board": board]
            if let r = a["ref"] as? String { info["ref"] = r }
            ui(info)
            return ("shown in Steerify", false)
        default: return ("Unknown tool \(name)", true)
        }
    }

    // MARK: Helpers

    /// add_mockup: mockups/<id>/mockup.json gets a new version (the screens must already be on disk).
    /// A request filed in the wrong project (the one open when it was filed) goes to the project it is about:
    /// record + screenshots + files copied to that board as a new filed request, closed here as moved (request r261211-154025).
    static func moveRequest(_ a: [String: Any], board: String) -> (String, Bool) {
        guard let rawId = a["id"] as? String,
              let target = (a["project"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !target.isEmpty
        else { return ("id and project are required", true) }
        let id = rawId.hasPrefix("request:") ? String(rawId.dropFirst(8)) : rawId
        let projects = ProjectStore.load()
        let here = (board as NSString).standardizingPath
        let t = target.lowercased()
        guard let dest = projects.first(where: { $0.id.lowercased() == t || $0.name.lowercased() == t }) else {
            return ("no paired project \"\(target)\"; paired: " + projects.map(\.name).joined(separator: ", "), true)
        }
        if (dest.boardDir as NSString).standardizingPath == here { return ("the request is already in \(dest.name)", true) }
        guard var r = RequestLog.raw(board).first(where: { $0["id"] as? String == id }) else { return ("no request \(id)", true) }
        if RequestLog.raw(dest.boardDir).contains(where: { $0["id"] as? String == id }) { return ("\(dest.name) already has request \(id)", true) }
        let fm = FileManager.default
        for rel in (r["imgs"] as? [String] ?? []) + (r["files"] as? [String] ?? []) {
            let from = (board as NSString).appendingPathComponent(rel), to = (dest.boardDir as NSString).appendingPathComponent(rel)
            guard fm.fileExists(atPath: from), !fm.fileExists(atPath: to) else { continue }
            try? fm.createDirectory(atPath: (to as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try? fm.copyItem(atPath: from, toPath: to)
        }
        let source = projects.first { ($0.boardDir as NSString).standardizingPath == here }?.name ?? "another project"
        // Fresh in the new project: its chapters, its triage, its session. The kind and the words stay.
        for k in ["became", "chapter", "note", "area", "effort", "kindBy"] { r.removeValue(forKey: k) }
        r["status"] = "filed"; r["became"] = [String](); r["movedFrom"] = source; r["updated"] = RequestLog.now()
        let moved = r
        guard RequestLog.edit(dest.boardDir, id: id, create: true, { $0 = moved }) else { return ("could not write \(dest.name)'s requests.json", true) }
        let why = (a["note"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        RequestLog.edit(board, id: id) { x in
            x["status"] = "discarded"; x["movedTo"] = dest.name; x["updated"] = RequestLog.now()
            x["note"] = "Moved to \(dest.name)" + (why.map { ": " + $0 } ?? "")
        }
        ui(["action": "refresh", "board": board]); ui(["action": "refresh", "board": dest.boardDir])
        return ("moved request:\(id) to \(dest.name): it waits there on Ready → New requests. Closed here; build nothing for it in this session.", false)
    }

    /// A test for the Test Mac: the testing branch is built and pushed here, in this process (the app's window never waits
    /// for git), then the job is handed to the app (TestMac.swift).
    static func testOnMac(_ a: [String: Any], board: String) -> (String, Bool) {
        let title = (a["title"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let plan = TestPlan.load(board), partId = (a["part"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let part = plan?.parts.first { $0.id == partId }
        if let partId, part == nil {
            return (plan.map { "No part \(partId) in the test plan. Parts:\n" + $0.lines } ?? "This project has no test plan (the Test Mac standard is not installed): send steps and how instead of part.", true)
        }
        var steps = (a["steps"] as? [String] ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if steps.isEmpty { steps = part?.steps ?? [] }
        guard !title.isEmpty, (1...12).contains(steps.count) else { return ("title and 1–12 steps are required" + (part == nil ? "" : " (\(part!.id) has no standard steps)"), true) }
        let how = (a["how"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? part?.how
        guard how != nil else { return ("how is required: the exact commands to build and start it", true) }
        let here = "Test it here instead, in the background: invisible or off screen first, never a window in front of the user's work or focused."
        if let part, part.place == .here { return ("\(part.name) is tested on this Mac in this project's test plan. " + here + "\nHow: \(part.how)", false) }
        guard let mac = TestMacStore.peer(.desk) else { return ("No Test Mac is connected (Settings › Test Mac). " + here, false) }
        let env = ProcessInfo.processInfo.environment
        var work = env["STEERIFY_WORKTREE"].flatMap { $0.isEmpty ? nil : $0 } ?? FileManager.default.currentDirectoryPath
        func commonDir(_ d: String) -> String? { Git.run(d, ["rev-parse", "--path-format=absolute", "--git-common-dir"])?.trimmingCharacters(in: .whitespacesAndNewlines) }
        // A part of another repo of the project is built from that repo; in the session's own repo its feature folder wins.
        if let r = part?.repo, let p = ProjectStore.read(board)?.resolveRepo(r) {
            guard p.exists else { return ("\(r) is not on this Mac (\(p.path)). " + here, false) }
            if commonDir(p.path) != commonDir(work) { work = p.path }
        }
        guard let common = commonDir(work), !common.isEmpty
        else { return ("This folder is not a git repo, so the Test Mac can't get the code. " + here, false) }
        let main = (common as NSString).lastPathComponent == ".git" ? (common as NSString).deletingLastPathComponent : work
        let repo = (main as NSString).lastPathComponent
        let rel = ((BoardFiles.json(board, "steerify.json") as? [String: Any])?["release"]).flatMap { try? JSONSerialization.data(withJSONObject: $0) }
            .flatMap { try? JSONDecoder().decode(ReleaseConfig.self, from: $0) }
        let base = rel?.repos[repo]?.branch ?? env["STEERIFY_RELEASE_BRANCH"] ?? "main"
        let item = env["STEERIFY_ITEM"].flatMap { $0.isEmpty ? nil : $0 }
        let named = env["STEERIFY_BRANCH"]?.replacingOccurrences(of: "steer/", with: "") ?? item.map { String($0.drop { $0 != ":" }.dropFirst()) } ?? title
        let slug = Worktree.slug(named), feature = slug.isEmpty ? "test" : slug
        let t = TestingBranch(repo: main, base: base, config: rel?.testing)
        guard let origin = t.origin() else { return ("\(repo) has no origin on GitHub or another server, so \(mac.name) can't get the code. " + here, false) }
        guard TestingBranch.safe(origin) else { return ("\(mac.name) can't clone \(origin). " + here, false) }
        do {
            let b = try t.build(feature: feature, workdir: work, files: a["files"] as? [String] ?? [])
            try t.push(b)
            var j = TestJob(id: UUID().uuidString, projectId: env["STEERIFY_PROJECT"] ?? "", item: item, session: env["STEERIFY_SESSION"] ?? "", title: String(title.prefix(80)),
                            steps: steps.map { String($0.prefix(400)) }, how: how, film: a["film"] as? Bool ?? part?.film ?? false,
                            repo: repo, origin: origin, branch: b.branch, commit: b.commit, features: b.features)
            j.part = part?.id
            // A check before a release runs on the Test Mac only: off or busy, it waits there (no countdown, never here).
            let release = part?.when == .beforeRelease
            if release { j.hold = true }
            j.save()
            DistributedNotificationCenter.default().postNotificationName(TestMac.channel, object: nil, userInfo: ["job": j.id], deliverImmediately: true)
            var out = "Sent to \(mac.name): \"\(j.title)\", \(steps.count) steps, on branch \(b.branch) at \(b.commit.prefix(8)) with \(b.features.joined(separator: " + "))."
            if !b.leftOut.isEmpty { out += "\nLeft out, they conflict with yours: \(b.leftOut.joined(separator: ", "))." }
            if !b.notCommitted.isEmpty {
                out += "\nNOT in the test, changed here but not committed: \(b.notCommitted.prefix(12).joined(separator: ", "))\(b.notCommitted.count > 12 ? "…" : ""). If some are yours, commit them or send again with files: […]."
            }
            return (out + "\nThe result is typed into this session when it is done: don't wait or poll. " + (release
                ? "A check before a release: if \(mac.name) is off it waits for it, never runs here. Then run the release with STEERIFY_CHECKED=<the parts that passed>."
                : "If \(mac.name) is off, Steerify asks you to run it here instead."), false)
        } catch let f as TestingBranch.Failure { return ("Not sent: " + f.why, true) }
        catch { return ("Not sent: \(error.localizedDescription)", true) }
    }

    static func addMockup(_ a: [String: Any], board: String) -> (String, Bool) {
        guard let id = a["id"] as? String, !id.isEmpty, id == BoardFiles.slug(id) else { return ("id is required, as a slug (lowercase, dashes)", true) }
        guard let title = a["title"] as? String, !title.isEmpty, let chapter = a["chapter"] as? String, !chapter.isEmpty else { return ("title and chapter are required", true) }
        let tracks = (BoardFiles.json(board, "board.json") as? [String: Any])?["tracks"] as? [[String: Any]] ?? []
        guard tracks.contains(where: { $0["name"] as? String == chapter }) else { return ("no chapter named \(chapter): use the exact name", true) }
        let raw = a["screens"] as? [[String: Any]] ?? []
        guard !raw.isEmpty else { return ("screens is required: [{file, caption, device}]", true) }
        let folder = (board as NSString).appendingPathComponent("mockups/\(id)")
        var screens: [[String: Any]] = [], missing: [String] = []
        for s in raw {
            var x: [String: Any] = ["caption": s["caption"] as? String ?? "", "device": s["device"] as? String == "phone" ? "phone" : "desktop"]
            if let f = s["focus"] as? [Any] {
                let r = f.compactMap { ($0 as? NSNumber)?.doubleValue }
                guard r.count == 4, r.allSatisfy({ (0...1).contains($0) }), r[2] > 0, r[3] > 0 else { return ("focus must be [x, y, w, h], 0–1 from the top-left of the screen", true) }
                x["focus"] = r
            }
            if let l = s["focusLabel"] as? String, !l.isEmpty { x["focusLabel"] = l }
            if let f = s["file"] as? String, !f.isEmpty {
                x["file"] = f
                let path = (folder as NSString).appendingPathComponent(f.split(separator: "?").first.map(String.init) ?? f)
                if !FileManager.default.fileExists(atPath: path) { missing.append("mockups/\(id)/\(f)") }
            } else if let p = s["proto"] as? String ?? s["img"] as? String, !p.isEmpty {
                x["proto"] = p
                let path = (board as NSString).appendingPathComponent(p.split(separator: "?").first.map(String.init) ?? p)
                if !FileManager.default.fileExists(atPath: path) { missing.append(p) }
            } else { return ("each screen needs file (in mockups/\(id)/) or proto (in the board)", true) }
            screens.append(x)
        }
        if !missing.isEmpty { return ("write these screens first: " + missing.joined(separator: ", "), true) }
        let file = (folder as NSString).appendingPathComponent("mockup.json")
        var m = (FileManager.default.contents(atPath: file).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }) ?? [:]
        var versions = m["versions"] as? [[String: Any]] ?? []
        let v = (versions.compactMap { $0["v"] as? Int }.max() ?? 0) + 1
        var ver: [String: Any] = ["v": v, "at": RequestLog.now(), "screens": screens]
        if let n = a["note"] as? String, !n.isEmpty { ver["note"] = n }
        versions.append(ver)
        m["id"] = id; m["title"] = title; m["chapter"] = chapter; m["versions"] = versions
        if let r = a["road"] as? String, !r.isEmpty { m["road"] = r }
        if let t = a["themes"] as? [String] { m["themes"] = t.filter { ["dark", "light"].contains($0) } }
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        guard let data = try? JSONSerialization.data(withJSONObject: m, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              (try? data.write(to: URL(fileURLWithPath: file), options: .atomic)) != nil else { return ("could not write \(file)", true) }
        ui(["action": "focus", "ref": "track:" + BoardFiles.slug(chapter), "message": "Mockup v\(v): \(title)", "board": board])
        return ("mockup \(id) v\(v) (\(screens.count) screens) on chapter \(chapter)", false)
    }

    struct AreaError: Error { let message: String }

    /// The delivered item with this id, if any (for re-deliveries that only send what changed).
    static func deliveredItem(_ board: String, id: String?) -> [String: Any]? {
        guard let id, !id.isEmpty, let d = BoardFiles.json(board, "delivered.json") else { return nil }
        let items = (d as? [String: Any])?["items"] as? [[String: Any]] ?? (d as? [[String: Any]] ?? [])
        return items.first { $0["id"] as? String == id }
    }

    /// The board.json area key for what a session wrote: the key itself, any case, or the area's name, or the one
    /// area whose key / name contains it. nil area = leave it (deliver.mjs says it is missing).
    static func resolveArea(_ given: String?, board: String) -> Result<String?, AreaError> {
        guard let given = given?.trimmingCharacters(in: .whitespaces), !given.isEmpty else { return .success(nil) }
        let areas = (BoardFiles.json(board, "board.json") as? [String: Any])?["areas"] as? [String: Any] ?? [:]
        guard !areas.isEmpty else { return .success(given) }
        let names = areas.mapValues { (($0 as? [String: Any])?["name"] as? String) ?? "" }
        let g = given.lowercased(), gs = BoardFiles.slug(given).lowercased()
        if areas[given] != nil { return .success(given) }
        if let k = names.keys.first(where: { $0.lowercased() == g || BoardFiles.slug($0).lowercased() == gs }) { return .success(k) }
        if let k = names.first(where: { $0.value.lowercased() == g || BoardFiles.slug($0.value).lowercased() == gs })?.key { return .success(k) }
        let words = { (s: String) in Set(BoardFiles.slug(s).lowercased().split(separator: "-").map(String.init)) }
        let gw = words(given)
        let near = names.filter { k, n in !gw.isDisjoint(with: words(k).union(words(n))) }
        if near.count == 1, let k = near.first?.key { return .success(k) }
        let list = names.keys.sorted().map { k in names[k]!.isEmpty ? k : "\(k) (\(names[k]!))" }.joined(separator: ", ")
        return .failure(AreaError(message: "area \"\(given)\" is not one of this board's areas. Use one of: \(list)"))
    }

    static func boardFileURL(_ s: String, board: String) -> String? { TestEnvs.boardFile(s, board: board) }

    private static func jsonString(_ v: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: v, options: [.fragmentsAllowed])).flatMap { String(data: $0, encoding: .utf8) } ?? "null"
    }

    /// The choice standard, shared by ask_choice and every page of ask_deck: `pros` / `cons` become ✓ / ✕ points (each
    /// option needs both), schemes are checked and drawn (SchemeStandard), every option shows something (ChoiceVisuals).
    /// Returns what is wrong, or nil when the choice is ready to write.
    private static func prepareChoice(_ d: inout [String: Any], board: String) -> String? {
        if var os = d["options"] as? [[String: Any]] {
            var missing: [String] = []
            for i in os.indices {
                var pts = os[i]["points"] as? [String] ?? []
                pts += (os[i]["pros"] as? [String] ?? []).map { "✓ " + $0 } + (os[i]["cons"] as? [String] ?? []).map { "✕ " + $0 }
                os[i]["points"] = pts; os[i]["pros"] = nil; os[i]["cons"] = nil
                if !pts.contains(where: { $0.hasPrefix("✓") }) || !pts.contains(where: { $0.hasPrefix("✕") }) { missing.append("\(os[i]["id"] ?? "?")") }
            }
            if !missing.isEmpty { return "Every option needs at least one pro and one con (pros: [...], cons: [...], or points starting with ✓ / ✕). Missing on: " + missing.joined(separator: ", ") }
            d["options"] = os
        }
        // How something works: options carry a `scheme` spec, drawn by the scheme standard (SchemeStandard.swift).
        if let problems = SchemeStandard.apply(&d, board: board) { return problems }
        return ChoiceVisuals.problems(d, board: board)
    }

    /// Edit board.json with node, keeping its own formatting (1-space JSON) so diffs stay small.
    private static func editBoard(_ board: String, _ js: String) -> (String, Bool) {
        let script = """
        const fs = require('fs'); const P = process.argv[1] + '/board.json';
        const raw = fs.readFileSync(P, 'utf8'); const b = JSON.parse(raw); let out = 'ok';
        const indent = (raw.match(/\\n( +)"/) || [, ' '])[1].length;
        try {
        \(js)
        } catch (e) { console.error(e.message); process.exit(1) }
        fs.writeFileSync(P, JSON.stringify(b, null, indent) + '\\n'); console.log(out);
        """
        return runNode(["-e", script, board], cwd: board)
    }

    private static func node(_ board: String, _ file: String, _ args: [String]) -> (String, Bool) {
        let path = (board as NSString).appendingPathComponent(file)
        guard FileManager.default.fileExists(atPath: path) else { return ("\(file) not found in the board folder", true) }
        let r = runNode([path] + args, cwd: board)
        if !r.1 { ui(["action": "refresh", "message": r.0.split(separator: "\n").last.map(String.init) ?? "delivered", "board": board]) }
        return r
    }

    private static func runNode(_ args: [String], cwd: String) -> (String, Bool) {
        guard let node = BoardServers.shared.node else { return ("node not found", true) }
        let r = BoardServers.exec(node, args, cwd: cwd, timeout: 60)
        let o = r.out.trimmingCharacters(in: .whitespacesAndNewlines), e = r.err.trimmingCharacters(in: .whitespacesAndNewlines)
        return r.status == 0 ? (o, false) : (e.isEmpty ? o : e, true)
    }

    /// UI actions for the running Steerify app (distributed notification: same user, instant).
    private static func ui(_ info: [String: String]) {
        DistributedNotificationCenter.default().postNotificationName(uiNotification, object: nil, userInfo: info, deliverImmediately: true)
    }

    private static func summary(_ board: String) -> String {
        let b = BoardFiles.json(board, "board.json") as? [String: Any] ?? [:]
        let dec = (BoardFiles.json(board, "decisions.json") as? [String: Any])?["choices"] as? [String: Any] ?? [:]
        let del = (BoardFiles.json(board, "delivered.json") as? [String: Any])?["items"] as? [[String: Any]] ?? []
        var lines: [String] = []
        var toTest: [String] = [], waiting: [String] = []
        for it in del {
            let id = it["id"] as? String ?? "", ver = it["version"] as? Int ?? 1
            let v = dec["ship:" + id] as? [String: Any] ?? [:]
            let pick = (v["v"] as? Int) == ver ? v["pick"] as? String : nil
            let title = it["title"] as? String ?? id
            if pick == nil { toTest.append("- test:\(id) — \(title)") }
            else if pick == "refine" || pick == "broken" { waiting.append("- test:\(id) — \(title) [\(pick!)] \((v["note"] as? String ?? "").prefix(160))") }
        }
        // A deck's pages are answered inside the deck: they are listed as one line, never as open choices.
        let open = (b["decisions"] as? [[String: Any]] ?? []).filter { dec[$0["id"] as? String ?? ""] == nil && $0["deck"] == nil }
            .map { "- choice:\($0["id"] ?? "") — \($0["title"] ?? "")" }
        let decks = (b["decks"] as? [[String: Any]] ?? []).map { d -> String in
            let st = deckState(d, decisions: b["decisions"] as? [[String: Any]] ?? [], dec: dec)
            return "- deck:\(d["id"] ?? "") — \(d["title"] ?? "") [\(st.picked) of \(st.total) picked · \(st.sent != nil ? "SENT: read it with get_item" : "the user is still picking, nothing to build yet")]"
        }
        var road: [String] = []
        for t in b["tracks"] as? [[String: Any]] ?? [] {
            for it in t["items"] as? [[Any]] ?? [] where ["wip", "you", "review"].contains(it.count > 1 ? (it[1] as? String ?? "") : "") {
                road.append("- [\(it[1])] \(it[0]) (\(t["name"] ?? ""))")
            }
        }
        lines.append("TO TEST (\(toTest.count))"); lines += toTest.prefix(15)
        lines.append("\nWAITING ON CLAUDE: refine/broken (\(waiting.count))"); lines += waiting.prefix(15)
        lines.append("\nOPEN CHOICES (\(open.count))"); lines += open.prefix(15)
        if !decks.isEmpty { lines.append("\nDECKS (\(decks.count))"); lines += decks.prefix(10) }
        lines.append("\nROADMAP in progress / review / waiting on the user (\(road.count))"); lines += road.prefix(25)
        let tasks = TaskStore.summary(board)
        if !tasks.isEmpty { lines.append("\nTASKS (\(tasks.count))"); lines += tasks.prefix(15) }
        return lines.joined(separator: "\n")
    }

    /// Where a deck stands: its pages in order, how many are picked (for their current revision), and when the user
    /// sent it (decisions.json `choices["deck:<id>"] = {pick: "sent", at}`; a revision after that reopens it).
    static func deckState(_ deck: [String: Any], decisions: [[String: Any]], dec: [String: Any]) -> (pages: [[String: Any]], picked: Int, total: Int, sent: String?) {
        let ids = (deck["topics"] as? [[String: Any]] ?? []).flatMap { $0["pages"] as? [String] ?? [] }
        let pages = ids.compactMap { id in decisions.first { $0["id"] as? String == id } }
        let picked = pages.filter { p in
            guard let v = dec[p["id"] as? String ?? ""] as? [String: Any], v["pick"] != nil, v["parked"] as? Bool != true else { return false }
            if let r = p["revisedAt"] as? String, let at = v["at"] as? String, at < r { return false }
            return true
        }.count
        let s = dec["deck:" + (deck["id"] as? String ?? "")] as? [String: Any]
        var sent = (s?["pick"] as? String) == "sent" ? s?["at"] as? String : nil
        if let at = sent, let r = deck["revisedAt"] as? String, at < r { sent = nil }
        return (pages, picked, pages.count, sent)
    }

    private static func getItem(_ ref: String, _ board: String) -> (String, Bool) {
        let parts = ref.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return ("ref must look like test:<id>", true) }
        let b = BoardFiles.json(board, "board.json") as? [String: Any] ?? [:]
        let dec = (BoardFiles.json(board, "decisions.json") as? [String: Any])?["choices"] as? [String: Any] ?? [:]
        var out: [String: Any] = ["ref": ref]
        switch parts[0] {
        case "session":
            guard let s = CopyRef.item(parts[1], board: board) else { return ("no session \(parts[1]) on this board or this Mac", true) }
            out["session"] = s
        case "test":
            let del = (BoardFiles.json(board, "delivered.json") as? [String: Any])?["items"] as? [[String: Any]] ?? []
            guard let it = del.first(where: { $0["id"] as? String == parts[1] }) else { return ("no To test item \(parts[1])", true) }
            out["item"] = it; out["verdict"] = dec["ship:" + parts[1]] ?? NSNull()
            // Every note of the current version in one place (request r261122-095541): Claude acts on them whatever the pick.
            let ver = dec["ship:" + parts[1]] as? [String: Any] ?? [:]
            let cur = it["version"] as? Int ?? 1
            if (ver["v"] as? Int) == cur {
                var notes: [String: Any] = [:]
                if let n = (ver["note"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !n.isEmpty { notes["card"] = n }
                let tests = it["tests"] as? [[String: Any]] ?? []
                let per = (ver["tests"] as? [String: Any] ?? [:]).compactMap { k, v -> [String: Any]? in
                    guard let i = Int(k), let d = v as? [String: Any] else { return nil }
                    let note = ((d["note"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard (d["refine"] as? Bool ?? false) || !note.isEmpty else { return nil }
                    let t = i < tests.count ? tests[i] : [:]
                    var x: [String: Any] = ["test": i + 1, "label": t["label"] ?? "", "note": note.isEmpty ? "(marked To refine, no words: look at its picture again)" : note]
                    if let img = t["img"] as? String { x["img"] = img.hasPrefix("/") ? img : (board as NSString).appendingPathComponent(img) }
                    return x
                }.sorted { ($0["test"] as? Int ?? 0) < ($1["test"] as? Int ?? 0) }
                if !per.isEmpty { notes["tests"] = per }
                let pins = (ver["pins"] as? [[String: Any]] ?? []).filter { p in (p["v"] as? Int).map { $0 == cur } ?? true }.map { p -> [String: Any] in
                    let img = p["img"] as? String ?? ""
                    return ["note": p["note"] ?? "", "x": p["x"] ?? 0, "y": p["y"] ?? 0, "img": img.hasPrefix("/") ? img : (board as NSString).appendingPathComponent(img)]
                }
                if !pins.isEmpty { notes["pinned"] = pins }
                if !notes.isEmpty {
                    notes["count"] = (notes["card"] == nil ? 0 : 1) + per.count + pins.count
                    out["user_notes"] = notes
                    out["how_to_read_the_notes"] = "Every note is a required change, whatever the pick. pick ok + notes = OK once the notes are applied: apply them (small changes), test, then release; a note bigger than a tweak → re-deliver for a new check. pick refine / broken / none → fix them and re-deliver with the same id. Pinned: open img, look at x/y (0–1 from the top-left). Say per note what you did: on the re-delivery set notesDone = one short line per note (≤ 8 words), in this order: card, tests by number, pinned. The new version starts clean and shows them as processed."
                }
            }
            // Shared with teammates (ShareTest.swift, choice share-test-result "use"): their marks per test. Advice until
            // the user presses "Use <name>'s answer", which copies them into the verdict / user_notes above.
            if let rd = FileManager.default.contents(atPath: (board as NSString).appendingPathComponent("reviews.json")),
               let ro = (try? JSONSerialization.jsonObject(with: rd)) as? [String: Any], let sh = ro["test:" + parts[1]] as? [String: Any],
               let ans = sh["answers"] as? [[String: Any]], !ans.isEmpty {
                let labels = (it["tests"] as? [[String: Any]] ?? []).map { $0["label"] as? String ?? "" }
                out["teammates"] = ans.map { a -> [String: Any] in
                    let marks = (a["marks"] as? [String: Any] ?? [:]).compactMap { k, m -> [String: Any]? in
                        guard let i = Int(k), let m = m as? [String: Any] else { return nil }
                        return ["test": i + 1, "label": i < labels.count ? labels[i] : "", "ok": m["ok"] ?? false, "note": m["note"] ?? ""]
                    }.sorted { ($0["test"] as? Int ?? 0) < ($1["test"] as? Int ?? 0) }
                    return ["name": a["name"] ?? "", "version": a["v"] ?? 1, "tests": marks, "note": a["note"] ?? "", "at": a["at"] ?? ""]
                }
                out["about_teammates"] = "Teammates who tried this card from its shared link (version = the card version they tested). Advice: the user's verdict and user_notes decide; a teammate's answer the user used is already copied there. Older versions: context only."
            }
            // Notes of an older version: already processed by an earlier delivery. Apart, never to act on again.
            let tl = (it["tests"] as? [[String: Any]] ?? []).map { $0["label"] as? String ?? "" }
            if let pn = BoardStore.previousNotes(entry: ver, version: cur, testLabels: tl, done: it["notesDone"] as? [String] ?? []), !pn.notes.isEmpty {
                var j = pn.json
                j["notes"] = (j["notes"] as? [[String: Any]] ?? []).map { n in
                    var n = n; if let img = n["img"] as? String, !img.hasPrefix("/") { n["img"] = (board as NSString).appendingPathComponent(img) }; return n }
                out["previous_notes"] = j
                out["about_previous_notes"] = "Notes on v\(pn.v ?? cur - 1), processed by this version (done = what it said it did). Context only: act on user_notes."
            }
        case "deck":
            guard let d = (b["decks"] as? [[String: Any]] ?? []).first(where: { $0["id"] as? String == parts[1] }) else { return ("no deck \(parts[1])", true) }
            let st = deckState(d, decisions: b["decisions"] as? [[String: Any]] ?? [], dec: dec)
            out["deck"] = d; out["picked"] = "\(st.picked) of \(st.total)"; out["sent"] = st.sent ?? NSNull()
            out["pages"] = st.pages.map { p -> [String: Any] in
                let pid = p["id"] as? String ?? "", v = dec[pid] as? [String: Any] ?? [:]
                let opts = p["options"] as? [[String: Any]] ?? []
                var row: [String: Any] = ["id": pid, "topic": p["topic"] ?? "", "title": p["title"] ?? "",
                                          "options": opts.map { "\($0["id"] ?? ""): \($0["label"] ?? "")" }]
                var stale = false
                if let r = p["revisedAt"] as? String, let at = v["at"] as? String, at < r { stale = true }
                if !stale, let pick = v["pick"] {
                    row["pick"] = pick
                    if let o = opts.first(where: { $0["id"] as? String == pick as? String }) { row["pick_label"] = o["label"] ?? "" }
                    if let n = v["note"] as? String, !n.isEmpty { row["note"] = n }
                    if let m = v["mix"] as? [String], !m.isEmpty { row["mix"] = m }
                }
                if !stale, let pins = v["pins"] as? [[String: Any]], !pins.isEmpty { row["pinned_notes"] = "\(pins.count): read them with get_item choice:\(pid)" }
                return row
            }
            if let n = (dec["deck:" + parts[1]] as? [String: Any])?["note"] as? String, !n.isEmpty { out["note"] = n }
            // Shared with teammates (ShareDeck.swift): their comments, advice only.
            if let rd = FileManager.default.contents(atPath: (board as NSString).appendingPathComponent("reviews.json")),
               let ro = (try? JSONSerialization.jsonObject(with: rd)) as? [String: Any], let sh = ro["deck:" + parts[1]] as? [String: Any],
               let ans = sh["answers"] as? [[String: Any]], !ans.isEmpty {
                out["teammates"] = ans.map { a in ["name": a["name"] ?? "", "comment": a["note"] ?? "", "at": a["at"] ?? ""] }
                out["about_teammates"] = "Comments from the deck's shared link. Advice only: the user's picks and notes decide."
            }
            out["how_to_read_the_deck"] = st.sent != nil
                ? "The user reviewed the deck and sent it: build from the whole set, in one piece of work. Per page: pick = the chosen option id, mix = other options to blend in, note = how. A page without pick was left open on purpose: ask it again alone (ask_choice) only if you cannot build without it. Deliver with choices: [every page id you built]."
                : "Not sent yet: the user is still picking (picks are saved as they go and may change). Build nothing from it. You hear the whole set once, when they press Send on the Review page."
        case "choice":
            guard let d = (b["decisions"] as? [[String: Any]] ?? []).first(where: { $0["id"] as? String == parts[1] }) else { return ("no choice \(parts[1])", true) }
            var slim = d; slim["options"] = (d["options"] as? [[String: Any]] ?? []).map { o in o.filter { $0.key != "mock" } }
            out["choice"] = slim; out["answer"] = dec[parts[1]] ?? NSNull()
            let entry = dec[parts[1]] as? [String: Any] ?? [:]
            let revised = d["revisedAt"] as? String
            if let pn = BoardStore.previousChoiceNotes(entry: entry, revisedAt: revised) {
                out["previous_notes"] = pn.json
                out["about_previous_notes"] = "The answer given before your last revision (\(revised ?? "")): processed. Context only."
                if let r = revised, let at = entry["at"] as? String, at < r { out["answer"] = NSNull() }
            }
            out["how_to_read_the_answer"] = "pick = the chosen option id (__note = the note is the answer); mix = other option ids to blend into it; note = how (and anything else). Multi-choices: pick is a list. pinned_notes = notes the user pinned on an option's picture: open img, look at x/y (0–1 from the top-left); each one on the picked option is a required change, build it and say per note what you did."
            // Shared for review (Review.swift, choice share-review-result "advice"): teammates' picks and notes.
            if let rd = FileManager.default.contents(atPath: (board as NSString).appendingPathComponent("reviews.json")),
               let ro = (try? JSONSerialization.jsonObject(with: rd)) as? [String: Any], let sh = ro[parts[1]] as? [String: Any],
               let ans = sh["answers"] as? [[String: Any]], !ans.isEmpty {
                out["reviewers"] = ans.map { a in ["name": a["name"] ?? "", "pick": a["pick"] ?? "", "note": a["note"] ?? "", "at": a["at"] ?? ""] }
                out["about_reviewers"] = "Teammates who answered the shared review link (pick = option id, \"\" = only a note). Advice only: build the user's pick; take reviewers' notes into account where they fit it, and say which you used."
            }
            let opts = d["options"] as? [[String: Any]] ?? []
            let pins = (((dec[parts[1]] as? [String: Any])?["pins"] as? [[String: Any]]) ?? []).filter { p in
                guard let r = revised else { return true }
                return ((p["at"] as? String) ?? r) >= r
            }
            if !pins.isEmpty {
                out["pinned_notes"] = pins.map { p -> [String: Any] in
                    let img = p["img"] as? String ?? ""
                    let i = opts.firstIndex { o in (o["id"] as? String) == (p["opt"] as? String) || (!img.isEmpty && (o["shot"] as? String) == img) }
                    var x: [String: Any] = ["note": p["note"] ?? "", "x": p["x"] ?? 0, "y": p["y"] ?? 0,
                                            "img": img.hasPrefix("/") ? img : (board as NSString).appendingPathComponent(img)]
                    if let i { x["option"] = opts[i]["id"] ?? NSNull(); x["letter"] = String(UnicodeScalar(65 + i)!) }
                    else { x["option"] = NSNull() }
                    return x
                }
            }
        case "req":
            for g in b["requirements"] as? [[String: Any]] ?? [] {
                if let r = (g["items"] as? [[String: Any]] ?? []).first(where: { $0["id"] as? String == parts[1] }) { out["requirement"] = r; out["group"] = g["h"] }
            }
            out["verdict"] = dec["req:" + parts[1]] ?? NSNull()
        case "track":
            let tracks = b["tracks"] as? [[String: Any]] ?? []
            let want = BoardFiles.slug(parts[1]).lowercased()
            let tslug = { (t: [String: Any]) in BoardFiles.slug((t["name"] as? String) ?? "").lowercased() }
            // Sessions slug the whole name; Steerify's slugs stop at 48 characters: match either way, if only one fits.
            let loose = tracks.filter { let s = tslug($0); return !s.isEmpty && (s.hasPrefix(want) || want.hasPrefix(s)) }
            guard let t = tracks.first(where: { tslug($0) == want || ($0["name"] as? String) == parts[1] }) ?? (loose.count == 1 ? loose.first : nil)
            else { return ("no roadmap chapter \(parts[1]). Chapters: " + tracks.compactMap { ($0["name"] as? String).map { "track:" + BoardFiles.slug($0) } }.joined(separator: ", "), true) }
            out["chapter"] = t["name"]; out["area"] = t["area"] ?? NSNull()
            out["items"] = (t["items"] as? [[Any]] ?? []).map { ["text": $0.first ?? "", "status": $0.count > 1 ? $0[1] : "todo"] }
        case "road":
            let want = BoardFiles.slug(parts[1]).lowercased()
            var hits: [(String, [Any])] = []
            for t in b["tracks"] as? [[String: Any]] ?? [] {
                for it in t["items"] as? [[Any]] ?? [] {
                    let s = BoardFiles.slug((it.first as? String) ?? "").lowercased()
                    if s == want || it.first as? String == parts[1] { hits = [((t["name"] as? String) ?? "", it)]; break }
                    if !s.isEmpty, s.hasPrefix(want) || want.hasPrefix(s) { hits.append(((t["name"] as? String) ?? "", it)) }
                }
                if hits.count == 1, BoardFiles.slug((hits[0].1.first as? String) ?? "").lowercased() == want { break }
            }
            guard hits.count == 1, let (chapter, it) = hits.first else { return ("no roadmap item \(parts[1])", true) }
            out["chapter"] = chapter; out["text"] = it.first ?? ""; out["status"] = it.count > 1 ? it[1] : "todo"
            if it.count > 2 { out["meta"] = it[2] }
        case "reqs":
            guard let g = (b["requirements"] as? [[String: Any]] ?? []).first(where: { BoardFiles.slug(($0["h"] as? String) ?? "") == parts[1] })
            else { return ("no requirements chapter \(parts[1])", true) }
            out["chapter"] = g["h"]
            out["items"] = (g["items"] as? [[String: Any]] ?? []).map { r -> [String: Any] in
                var x = r; x["verdict"] = dec["req:" + (r["id"] as? String ?? "")] ?? NSNull(); return x }
        case "request":
            guard let r = RequestLog.raw(board).first(where: { $0["id"] as? String == parts[1] }) else { return ("no request \(parts[1])", true) }
            var x = r
            x["imgs"] = (r["imgs"] as? [String] ?? []).map { (board as NSString).appendingPathComponent($0) }
            if let f = r["files"] as? [String] { x["files"] = f.map { (board as NSString).appendingPathComponent($0) } }
            out["request"] = x
        case "task":
            let (tasks, runs) = TaskStore.raw(board)
            guard let t = tasks.first(where: { $0["id"] as? String == parts[1] }) else { return ("no task \(parts[1])", true) }
            out["task"] = t
            out["runs"] = Array(runs.filter { $0["task"] as? String == parts[1] }.sorted { ($0["started"] as? String ?? "") > ($1["started"] as? String ?? "") }.prefix(8))
            if let e = t["every"] as? String, let s = TaskSchedule(e) { out["schedule"] = s.describe }
        case "mockup":
            guard let d = FileManager.default.contents(atPath: (board as NSString).appendingPathComponent("mockups/\(parts[1])/mockup.json")),
                  let m = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return ("no mockup \(parts[1])", true) }
            out["mockup"] = m
            let entry = dec["mockup:" + parts[1]] as? [String: Any] ?? [:]
            let cur = (m["versions"] as? [[String: Any]] ?? []).compactMap { $0["v"] as? Int }.max() ?? 1
            out["current_version"] = cur
            out["looks_right"] = entry["pick"] as? String == "ok" && (entry["v"] as? Int) == cur
            out["note"] = entry["note"] ?? ""
            let pins = (entry["pins"] as? [[String: Any]] ?? []).filter { ($0["v"] as? Int ?? cur) == cur }
            out["pinned_notes"] = pins.map { p -> [String: Any] in
                let img = p["img"] as? String ?? ""
                return ["note": p["note"] ?? "", "x": p["x"] ?? 0, "y": p["y"] ?? 0, "screen": img, "file": (board as NSString).appendingPathComponent(img.split(separator: "?").first.map(String.init) ?? img)]
            }
            out["how_to_read_the_answer"] = "looks_right = the user approved the current version: build it. pinned_notes = notes on a screen of the current version (x/y 0–1 from the top-left of the screen): each is a required change; make a new version with add_mockup (same id) and say per note what you did. note = about the whole mockup."
        default:
            return ("unknown ref kind; use test:, choice:, req:, road:, track:, reqs:, request:, task:, mockup:", true)
        }
        return (jsonString(out), false)
    }
}
