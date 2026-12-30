#!/usr/bin/python3 -I
"""Tests of lib/changelist-mcp-server against a stand-in PhpStorm MCP server.

The stand-in answers get_changelists and move_changes_to_changelist the way
PhpStorm does: a projectPath inside an open project gets an answer, any
other projectPath gets isError. It records every call.

Run: python3 -I test/changelist-mcp-server-tests.py
"""

import json
import os
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
SERVER = os.path.join(ROOT, "lib", "changelist-mcp-server")
KEY = "k" * 40


def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    port = s.getsockname()[1]
    s.close()
    return port


def git_changes(repo):
    """Paths with a staged or unstaged change, untracked files excluded."""
    out = subprocess.run(["git", "-C", repo, "status", "--porcelain", "--untracked-files=all"],
                         capture_output=True, text=True, check=True).stdout
    return {line[3:] for line in out.splitlines() if not line.startswith("??")}


class FakePhpStorm:
    """Stand-in for PhpStorm's MCP server.

    Like PhpStorm, it learns about a change to the Git index only when its
    view is refreshed: here, only on invoke_ide_action ChangesView.Refresh
    (and when refresh_works is True). move_changes_to_changelist moves only
    the changes it knows and names the other files in
    filesWithoutPendingChanges. Changes that a refresh finds go to the
    changeset "Changes".
    """

    def __init__(self):
        self.open_projects = []
        self.calls = []
        self.refresh_works = True
        self.sets = {}  # project -> {changeset name: set of paths}
        fake = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, format, *args):
                pass

            def do_POST(self):
                msg = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
                if msg.get("id") is None:
                    self.send_response(202)
                    self.send_header("Content-Length", "0")
                    self.end_headers()
                    return
                if msg["method"] == "initialize":
                    result = {"protocolVersion": "2025-06-18", "capabilities": {"tools": {}},
                              "serverInfo": {"name": "fake", "version": "1"}}
                else:
                    name = msg["params"]["name"]
                    args = msg["params"]["arguments"]
                    fake.calls.append((name, args))
                    result = fake.tool(name, args)
                body = json.dumps({"jsonrpc": "2.0", "id": msg["id"], "result": result}).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

        self.port = free_port()
        self.httpd = ThreadingHTTPServer(("127.0.0.1", self.port), Handler)
        threading.Thread(target=self.httpd.serve_forever, daemon=True).start()

    def url(self):
        return f"http://127.0.0.1:{self.port}/mcp"

    def project_of(self, path):
        # Like PhpStorm: the path is compared as given, symlinks unresolved,
        # with the path each project was opened from.
        path = os.path.normpath(path) if path else ""
        for p in self.open_projects:
            if path == p or path.startswith(p + os.sep):
                return p
        return None

    def refresh(self, project):
        sets = self.sets.setdefault(project, {"Changes": set()})
        known = set().union(*sets.values())
        sets["Changes"] |= git_changes(project) - known

    def changeset_of(self, project, path):
        for name, paths in self.sets.get(project, {}).items():
            if path in paths:
                return name
        return None

    def tool(self, name, args):
        project = self.project_of(args.get("projectPath", ""))
        if project is None:
            listing = json.dumps({"projects": [{"path": p} for p in self.open_projects]})
            return {"content": [{"type": "text", "text":
                    f"`projectPath`=`{args.get('projectPath')}` doesn't correspond to any open project.\n"
                    f" Currently open projects: {listing}"}],
                    "isError": True}
        sets = self.sets.setdefault(project, {"Changes": set()})
        if name == "get_changelists":
            data = {"changeLists": [{"name": n, "files": sorted(p)} for n, p in sets.items()]}
        elif name == "invoke_ide_action":
            if args.get("actionId") == "ChangesView.Refresh" and self.refresh_works:
                self.refresh(project)
            data = {"invoked": args.get("actionId")}
        elif name == "move_changes_to_changelist":
            target = sets.setdefault(args["changeListName"], set())
            moved, without = [], []
            for f in args["files"]:
                if self.changeset_of(project, f) is None:
                    without.append(f)
                    continue
                for paths in sets.values():
                    paths.discard(f)
                target.add(f)
                moved.append(f)
            data = {"changeListName": args["changeListName"], "movedFiles": moved}
            if without:
                data["filesWithoutPendingChanges"] = without
        else:
            data = {}
        return {"content": [{"type": "text", "text": json.dumps(data)}], "isError": False}


def git(cwd, *args):
    subprocess.run(["git", "-C", cwd, *args], check=True, capture_output=True)


def make_repo(parent, name):
    path = os.path.join(parent, name)
    os.makedirs(path)
    git(path, "init", "-q")
    git(path, "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "--allow-empty", "-m", "init")
    return os.path.realpath(path)


def tracked(repo, rel):
    return subprocess.run(["git", "-C", repo, "ls-files", "--error-unmatch", "--", rel],
                          capture_output=True).returncode == 0


class ServerTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        t = self.tmp.name
        self.agent_project = make_repo(t, "agent-project")
        self.other = make_repo(t, "other")
        self.closed = make_repo(t, "closed")
        for repo in (self.agent_project, self.other, self.closed):
            os.makedirs(os.path.join(repo, "src"))
            for name in ("old.js", "same.js"):
                with open(os.path.join(repo, "src", name), "w") as fh:
                    fh.write("1\n")
            git(repo, "add", "src")
            git(repo, "-c", "user.email=t@t", "-c", "user.name=t", "commit", "-q", "-m", "files")
            with open(os.path.join(repo, "src", "old.js"), "w") as fh:
                fh.write("2\n")
            with open(os.path.join(repo, "src", "new.js"), "w") as fh:
                fh.write("x\n")
        self.phpstorm = FakePhpStorm()
        self.phpstorm.open_projects = [self.agent_project, self.other]
        # PhpStorm's view when the request comes: old.js modified, new.js
        # unversioned.
        for repo in self.phpstorm.open_projects:
            self.phpstorm.refresh(repo)
        key_file = os.path.join(t, "key")
        with open(key_file, "w") as fh:
            fh.write(KEY + "\n")
        self.port = free_port()
        self.proc = subprocess.Popen(
            [sys.executable, "-I", SERVER, "--port", str(self.port), "--key-file", key_file,
             "--project", self.agent_project, "--phpstorm-url", self.phpstorm.url(),
             "--parent-pid", str(os.getpid()), "--refresh-timeout", "2"],
            stderr=subprocess.DEVNULL)
        for _ in range(100):
            try:
                socket.create_connection(("127.0.0.1", self.port), timeout=0.1).close()
                break
            except OSError:
                time.sleep(0.05)

    def tearDown(self):
        self.proc.terminate()
        self.proc.wait()
        self.phpstorm.httpd.shutdown()
        self.tmp.cleanup()

    def call(self, arguments, tool="move_to_changelist"):
        body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                           "params": {"name": tool, "arguments": arguments}}).encode()
        req = urllib.request.Request(f"http://127.0.0.1:{self.port}/mcp", data=body, method="POST",
                                     headers={"Content-Type": "application/json",
                                              "Authorization": f"Bearer {KEY}"})
        with urllib.request.urlopen(req, timeout=10) as resp:
            return json.loads(resp.read())["result"]

    def moves(self):
        return [a for n, a in self.phpstorm.calls if n == "move_changes_to_changelist"]

    def names(self):
        return [n for n, _ in self.phpstorm.calls]

    def test_agent_project_by_default(self):
        result = self.call({"files": ["src/old.js", "src/new.js"], "changeListName": "c"})
        self.assertFalse(result["isError"], result)
        self.assertTrue(tracked(self.agent_project, "src/new.js"))
        self.assertEqual(self.moves()[0]["projectPath"], self.agent_project)
        self.assertEqual(self.phpstorm.changeset_of(self.agent_project, "src/new.js"), "c")
        self.assertEqual(self.phpstorm.changeset_of(self.agent_project, "src/old.js"), "c")

    def test_other_project_open_in_phpstorm(self):
        result = self.call({"files": ["src/new.js"], "changeListName": "c", "projectPath": self.other})
        self.assertFalse(result["isError"], result)
        self.assertTrue(tracked(self.other, "src/new.js"))
        self.assertFalse(tracked(self.agent_project, "src/new.js"))
        self.assertEqual(self.moves()[0]["projectPath"], self.other)
        self.assertEqual(self.phpstorm.changeset_of(self.other, "src/new.js"), "c")

    def test_refresh_comes_before_the_move(self):
        self.call({"files": ["src/new.js"], "changeListName": "c"})
        names = self.names()
        refresh = [i for i, (n, a) in enumerate(self.phpstorm.calls)
                   if n == "invoke_ide_action" and a.get("actionId") == "ChangesView.Refresh"]
        self.assertTrue(refresh, names)
        self.assertLess(refresh[0], names.index("move_changes_to_changelist"), names)

    def test_new_file_phpstorm_never_sees_fails_without_moving(self):
        self.phpstorm.refresh_works = False
        result = self.call({"files": ["src/old.js", "src/new.js"], "changeListName": "c"})
        self.assertTrue(result["isError"], result)
        text = result["content"][0]["text"]
        self.assertIn("src/new.js", text)
        self.assertIn("PhpStorm", text)
        self.assertEqual(self.moves(), [])

    def test_file_missing_from_changeset_after_move_is_an_error(self):
        result = self.call({"files": ["src/old.js", "src/same.js"], "changeListName": "c"})
        self.assertTrue(result["isError"], result)
        text = " ".join(c["text"] for c in result["content"])
        self.assertIn("src/same.js", text)
        self.assertEqual(self.phpstorm.changeset_of(self.agent_project, "src/old.js"), "c")

    def test_project_not_open_in_phpstorm_is_refused(self):
        result = self.call({"files": ["src/new.js"], "changeListName": "c", "projectPath": self.closed})
        self.assertTrue(result["isError"], result)
        self.assertIn("not open in PhpStorm", result["content"][0]["text"])
        self.assertFalse(tracked(self.closed, "src/new.js"))
        self.assertEqual(self.moves(), [])

    def test_relative_project_path_is_refused(self):
        result = self.call({"files": ["src/new.js"], "changeListName": "c", "projectPath": "other"})
        self.assertTrue(result["isError"], result)
        self.assertEqual(self.phpstorm.calls, [])

    def open_other_through_symlink(self):
        """PhpStorm has <other> open under a symlink path only."""
        link = os.path.join(self.tmp.name, "link-to-other")
        os.symlink(self.other, link)
        self.phpstorm.open_projects = [self.agent_project, link]
        self.phpstorm.refresh(link)
        return link

    def test_project_opened_through_symlink_asked_for_by_symlink(self):
        link = self.open_other_through_symlink()
        result = self.call({"files": ["src/new.js"], "changeListName": "c", "projectPath": link})
        self.assertFalse(result["isError"], result)
        self.assertTrue(tracked(self.other, "src/new.js"))
        self.assertEqual(self.moves()[0]["projectPath"], link)
        self.assertEqual(self.phpstorm.changeset_of(link, "src/new.js"), "c")

    def test_project_opened_through_symlink_asked_for_by_real_path(self):
        link = self.open_other_through_symlink()
        result = self.call({"files": ["src/new.js"], "changeListName": "c", "projectPath": self.other})
        self.assertFalse(result["isError"], result)
        self.assertEqual(self.moves()[0]["projectPath"], link)
        self.assertEqual(self.phpstorm.changeset_of(link, "src/new.js"), "c")

    def test_project_opened_by_real_path_asked_for_by_symlink(self):
        link = os.path.join(self.tmp.name, "link-to-other")
        os.symlink(self.other, link)
        result = self.call({"files": ["src/new.js"], "changeListName": "c", "projectPath": link})
        self.assertFalse(result["isError"], result)
        self.assertEqual(self.moves()[0]["projectPath"], self.other)
        self.assertEqual(self.phpstorm.changeset_of(self.other, "src/new.js"), "c")

    def test_symlink_to_a_closed_project_is_refused(self):
        link = os.path.join(self.tmp.name, "link-to-closed")
        os.symlink(self.closed, link)
        result = self.call({"files": ["src/new.js"], "changeListName": "c", "projectPath": link})
        self.assertTrue(result["isError"], result)
        self.assertIn("not open in PhpStorm", result["content"][0]["text"])
        self.assertFalse(tracked(self.closed, "src/new.js"))
        self.assertEqual(self.moves(), [])

    def test_tool_schema_offers_project_path(self):
        body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/list"}).encode()
        req = urllib.request.Request(f"http://127.0.0.1:{self.port}/mcp", data=body, method="POST",
                                     headers={"Content-Type": "application/json",
                                              "Authorization": f"Bearer {KEY}"})
        with urllib.request.urlopen(req, timeout=10) as resp:
            tools = json.loads(resp.read())["result"]["tools"]
        names = {t["name"] for t in tools}
        self.assertEqual(names, {"move_to_changelist", "unstage_files"})
        for tool in tools:
            self.assertIn("projectPath", tool["inputSchema"]["properties"])

    def test_unstage_new_file_removes_it_from_index_and_keeps_it(self):
        self.call({"files": ["src/new.js"], "changeListName": "c"})
        self.assertTrue(tracked(self.agent_project, "src/new.js"))
        result = self.call({"files": ["src/new.js"]}, "unstage_files")
        self.assertFalse(result["isError"], result)
        self.assertFalse(tracked(self.agent_project, "src/new.js"))
        with open(os.path.join(self.agent_project, "src", "new.js")) as fh:
            self.assertEqual(fh.read(), "x\n")
        self.assertIn("unstaged: src/new.js", result["content"][0]["text"])
        self.assertEqual(self.phpstorm.calls[-1][0], "invoke_ide_action")
        self.assertEqual(self.phpstorm.calls[-1][1]["actionId"], "ChangesView.Refresh")

    def test_unstage_modified_file_keeps_the_working_tree(self):
        git(self.agent_project, "add", "src/old.js")
        result = self.call({"files": ["src/old.js"]}, "unstage_files")
        self.assertFalse(result["isError"], result)
        self.assertIn("unstaged: src/old.js", result["content"][0]["text"])
        with open(os.path.join(self.agent_project, "src", "old.js")) as fh:
            self.assertEqual(fh.read(), "2\n")
        cached = subprocess.run(["git", "-C", self.agent_project, "diff", "--cached", "--name-only"],
                                 capture_output=True, text=True, check=True).stdout
        self.assertEqual(cached.strip(), "")

    def test_unstage_leaves_files_with_nothing_staged_alone(self):
        result = self.call({"files": ["src/old.js"]}, "unstage_files")
        self.assertFalse(result["isError"], result)
        self.assertIn("nothing staged", result["content"][0]["text"])

    def test_unstage_refuses_paths_outside_the_work_tree(self):
        with open(os.path.join(self.tmp.name, "outside.txt"), "w") as fh:
            fh.write("x\n")
        result = self.call({"files": [
            "../outside.txt",
            os.path.join(self.agent_project, "src", "old.js"),
            ".git/config",
            "src",
        ]}, "unstage_files")
        self.assertFalse(result["isError"], result)
        text = result["content"][0]["text"]
        self.assertIn("outside the work tree", text)
        self.assertIn("absolute path", text)
        self.assertIn("inside .git", text)
        self.assertIn("a directory, not a file", text)

    def test_unstage_other_project_open_in_phpstorm(self):
        self.call({"files": ["src/new.js"], "changeListName": "c", "projectPath": self.other})
        result = self.call({"files": ["src/new.js"], "projectPath": self.other}, "unstage_files")
        self.assertFalse(result["isError"], result)
        self.assertFalse(tracked(self.other, "src/new.js"))
        self.assertEqual(self.phpstorm.calls[-1][1]["projectPath"], self.other)

    def test_unstage_uses_rm_cached_when_there_is_no_head(self):
        empty = make_repo(self.tmp.name, "unborn")
        subprocess.run(["git", "-C", empty, "update-ref", "-d", "HEAD"], capture_output=True)
        with open(os.path.join(empty, "a.txt"), "w") as fh:
            fh.write("a\n")
        git(empty, "add", "a.txt")
        self.phpstorm.open_projects.append(empty)
        self.phpstorm.refresh(empty)
        result = self.call({"files": ["a.txt"], "projectPath": empty}, "unstage_files")
        self.assertFalse(result["isError"], result)
        self.assertFalse(tracked(empty, "a.txt"))
        self.assertTrue(os.path.exists(os.path.join(empty, "a.txt")))


if __name__ == "__main__":
    unittest.main(verbosity=2)
