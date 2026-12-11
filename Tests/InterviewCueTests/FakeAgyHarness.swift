import Foundation
@testable import InterviewCue

/// Creates an isolated temporary directory containing an executable fake `agy` Python script
/// that faithfully mirrors `agy models` and `agy --input-format stream-json --output-format stream-json`
/// for deterministic stress & failure-mode unit tests.
final class FakeAgyHarness {
    let directoryURL: URL
    let binaryURL: URL

    init() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("InterviewCueFakeAgy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.directoryURL = dir
        self.binaryURL = dir.appendingPathComponent("agy")

        let script = """
        #!/usr/bin/env python3
        import json
        import os
        import sys
        import time

        ctrl_dir = os.path.dirname(os.path.abspath(__file__))

        def read_file(name, default):
            path = os.path.join(ctrl_dir, name)
            try:
                with open(path, "r", encoding="utf-8") as f:
                    return f.read().strip()
            except FileNotFoundError:
                return default

        def write_file(name, value):
            path = os.path.join(ctrl_dir, name)
            with open(path, "w", encoding="utf-8") as f:
                f.write(value)

        def append_log(name, line):
            path = os.path.join(ctrl_dir, name)
            with open(path, "a", encoding="utf-8") as f:
                f.write(line + "\\n")

        def emit(obj):
            sys.stdout.write(json.dumps(obj, ensure_ascii=False) + "\\n")
            sys.stdout.flush()

        args = sys.argv[1:]
        if len(args) >= 1 and args[0] == "models":
            sys.stdout.write("Fetching available models...\\n")
            sys.stdout.write("good-low\\tGood (Low)\\n")
            sys.stdout.write("good-medium\\tGood (Medium)\\n")
            sys.stdout.flush()
            sys.exit(0)

        model = ""
        i = 0
        while i < len(args):
            if args[i] == "--model" and i + 1 < len(args):
                model = args[i + 1]
                i += 2
            else:
                i += 1

        append_log("spawns.log", model)

        if model.startswith("bad"):
            sys.stderr.write(f'error: invalid model selection (--model "{model}" --effort ""): model {model} is not recognized as a known model or custom model in settings\\n')
            sys.stderr.flush()
            sys.exit(1)

        emit({"event": "init", "conversation_id": "c1", "init": {"model": model}})

        step_index = 0
        num_turns = 0

        for raw in sys.stdin:
            raw = raw.strip()
            if not raw:
                continue
            try:
                msg = json.loads(raw)
            except Exception:
                continue
            content = ""
            if isinstance(msg.get("message"), dict):
                c = msg["message"].get("content", "")
                if isinstance(c, str):
                    content = c
            num_turns += 1
            step_index += 1

            if "[SYSTEM_WARMUP]" in content:
                warm_delay = float(read_file("warm_delay", "0.2"))
                time.sleep(warm_delay)
                emit({"event": "step_update", "step_update": {"conversation_id": "c1", "step_index": step_index, "state": "DONE", "step_type": "agent_response", "text_delta": "READY"}})
                emit({"event": "result", "result": {"conversation_id": "c1", "status": "SUCCESS", "response": "READY", "num_turns": num_turns}})
                continue

            mode = read_file("mode", "normal")
            append_log("turns.log", mode)

            if mode == "hang-once":
                write_file("mode", "normal")
                time.sleep(3600)
                sys.exit(0)

            if mode == "crash-once":
                write_file("mode", "normal")
                emit({"event": "step_update", "step_update": {"conversation_id": "c1", "step_index": step_index, "state": "ACTIVE", "step_type": "agent_response", "text_delta": "partial"}})
                sys.exit(3)

            first_delay = float(read_file("first_delay", "0.1"))
            chunk_delay = float(read_file("chunk_delay", "0.05"))
            time.sleep(first_delay)

            q_part = content
            marker = "Interviewer Question:"
            if marker in content:
                q_part = content.split(marker, 1)[1]

            has_cjk = any("\\u4e00" <= ch <= "\\u9fff" for ch in q_part)
            chunks = ["我之前", "负责过", "这个项目。"] if has_cjk else ["In my last role, ", "I led ", "this project."]

            for idx, chunk in enumerate(chunks):
                if idx > 0:
                    time.sleep(chunk_delay)
                emit({"event": "step_update", "step_update": {"conversation_id": "c1", "step_index": step_index, "state": "ACTIVE", "step_type": "agent_response", "text_delta": chunk}})

            emit({"event": "step_update", "step_update": {"conversation_id": "c1", "step_index": step_index, "state": "DONE", "step_type": "agent_response", "text_delta": "\\n"}})
            full_text = "".join(chunks)
            emit({"event": "result", "result": {"conversation_id": "c1", "status": "SUCCESS", "response": full_text, "num_turns": num_turns}})
        """

        try script.write(to: binaryURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binaryURL.path)
    }

    func setControl(_ name: String, value: String) throws {
        try value.write(to: directoryURL.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    func spawnLines() -> [String] {
        let url = directoryURL.appendingPathComponent("spawns.log")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return text.components(separatedBy: .newlines).filter { !$0.isEmpty }
    }

    func makeSettings(modelName: String = "good-low") -> InterviewSettings {
        InterviewSettings(
            companyName: "TestCo",
            roleTitle: "Senior Engineer",
            candidateSummary: "6 years backend experience",
            backend: .agy,
            modelName: modelName,
            customBinaryPath: binaryURL.path
        )
    }

    func makeFastTimeouts() -> AgentTimeoutConfig {
        AgentTimeoutConfig(
            initSeconds: 5,
            warmFirstToken: 5,
            warmTotal: 8,
            firstToken: 2,
            idle: 2,
            total: 6
        )
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: directoryURL)
    }
}
