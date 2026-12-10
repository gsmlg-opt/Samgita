"""Exercise a built release and its proxy using an account-free ACP peer."""
import contextlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import uuid


def run(release):
    peer = Path(__file__).resolve().parent / "fixtures" / "acp_peer.py"
    with tempfile.TemporaryDirectory(prefix="sg-host-") as temp:
        base = Path(temp)
        socket = base / "h.sock"
        shim = base / "cli"
        shim.write_text(f"#!{shutil.which('sh')}\nexec '{sys.executable}' '{peer}'\n")
        shim.chmod(0o700)
        config = base / "config.json"
        preset = dict(profile="antigravity", account_version="fixture", config_dir=temp,
                      executable=str(shim))
        config.write_text(json.dumps(dict(roots=[temp], socket=str(socket),
                                     state_dir=str(base / "journal"), instances={"dev": preset})))
        env = dict(os.environ, SAMGITA_CLI_HOST_CONFIG=str(config), ERL_FLAGS="+S 2:2",
                   RELEASE_DISTRIBUTION="none")
        env.pop("SHELL", None)
        binding = dict(session_id="release-smoke", profile="antigravity", instance_id="dev",
                       account_version="fixture", workspace=temp)
        proxy = [str(release / "bin" / "samgita-cli-proxy"), str(socket)]

        def request(method, **extra):
            return dict(v=1, id=str(uuid.uuid4()), capability="cli_sessions.v1",
                        method=method, params={**binding, **extra})

        def frame(req):
            return (json.dumps(req) + "\n").encode()

        def dispatch(req):
            output = subprocess.check_output(proxy, input=frame(req), timeout=5)
            response = json.loads(output)
            assert response["id"] == req["id"] and response["capability"] == req["capability"]
            return response["result"]

        def wait_for(observation):
            deadline = time.monotonic() + 6
            while time.monotonic() < deadline:
                value = observation()
                if value:
                    return value
                time.sleep(0.04)
            raise RuntimeError("fixture observation timed out")

        def until(status):
            def snapshot():
                state = dispatch(request("sync"))
                return state if state["status"] == status else None
            return wait_for(snapshot)

        @contextlib.contextmanager
        def host(abrupt=False):
            with (base / "release.log").open("ab") as log:
                daemon = subprocess.Popen([str(release / "bin" / "samgita_cli_host"), "start"],
                                          cwd=base, stdout=log, stderr=log, env=env)
                try:
                    def ready():
                        if daemon.poll() is not None:
                            raise RuntimeError("host exited during startup")
                        import socket as net
                        with net.socket(net.AF_UNIX) as connection:
                            return connection.connect_ex(str(socket)) == 0
                    wait_for(ready)
                    yield
                finally:
                    if daemon.poll() is None:
                        if abrupt:
                            daemon.kill()
                        else:
                            daemon.terminate()
                        try:
                            daemon.wait(timeout=8)
                        except subprocess.TimeoutExpired:
                            daemon.kill()
                            daemon.wait(timeout=2)

        def verify_single_writer():
            alternate = base / "alternate.json"
            alternate.write_text(json.dumps({**json.loads(config.read_text()),
                                             "socket": str(base / "other.sock")}))
            other_env = dict(env, SAMGITA_CLI_HOST_CONFIG=str(alternate))
            rejected = subprocess.run([str(release / "bin" / "samgita_cli_host"), "start"],
                                      cwd=base, env=other_env, stdout=subprocess.PIPE,
                                      stderr=subprocess.STDOUT, timeout=12, check=False)
            assert rejected.returncode != 0 and b"journal locked" in rejected.stdout
            assert not (base / "other.sock").exists()

        with host(abrupt=True):
            verify_single_writer()
            reqs = [request("probe"), request("open")]
            lines = subprocess.check_output(proxy, input=b"".join(map(frame, reqs)), timeout=5)
            probe, opened = map(json.loads, lines.splitlines())
            assert probe["result"]["binary_version"] == "1.2.3"
            assert opened["result"]["status"] == "opening"
            first = until("ready")
            dispatch(request("prompt", generation=first["generation"],
                             command_id="first-turn", text="hold"))
            waiting = until("running")
            assert waiting["native_id"] == first["native_id"]
            assert waiting["command_id"] == "first-turn"

        with host():
            interrupted = until("uncertain")
            assert interrupted["generation"] != first["generation"]
            assert interrupted["command_id"] == "first-turn"
            dispatch(request("recover", generation=interrupted["generation"]))
            loaded = until("uncertain")
            assert loaded["native_id"] == first["native_id"]
            assert [item["text"] for item in loaded["items"]] == ["old question", "old answer"]
            gen = loaded["generation"]
            dispatch(request("reconcile", generation=gen, command_id="first-turn"))
            duplicate = dispatch(request("prompt", generation=gen, command_id="first-turn",
                                         text="hold"))
            assert duplicate["receipt"]["status"] == "acknowledged"
            dispatch(request("prompt", generation=gen, command_id="next-turn", text="next"))
            done = until("ready")
            assert any(item.get("text") == "echo next" for item in done["items"])
            assert any(item["kind"] == "diff" for item in done["items"])
    print("Release restart, proxy reconnect, explicit history load and receipt reconciliation passed.")


if __name__ == "__main__":
    run(Path(sys.argv[1]).resolve())
