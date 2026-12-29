"""Use only for a new cableprobe installation and a temporary Swift test copy."""
import signal, os, re, pathlib, subprocess as sp, sys, tempfile, time
from contextlib import ExitStack

if len(sys.argv) < 2 or sys.argv[2:] not in ([], ["--accessory"], ["--native"]):
    raise SystemExit("verify.py FIXTURE_DIR [--accessory | --native]")
native = sys.argv[2:] == ["--native"]
aoa = native or sys.argv[2:] == ["--accessory"]
base = pathlib.Path(sys.argv[1]).resolve()
fixture = pathlib.Path(tempfile.mkdtemp(dir=base, prefix="fixture-"))
suffix = os.environ.get("SPARK_USB_PROBE_SUFFIX", "cableprobe")
if not re.fullmatch(r"cableprobe[a-z0-9]*", suffix):
    raise SystemExit("Invalid USB probe suffix")
package = "dev.sparkcloud.spark2.beta." + suffix
def adb(*args, **kwargs):
    return sp.run(["adb", "-d", *args], stdout=sp.PIPE, check=True, timeout=20, **kwargs).stdout
def wait_for(path, proc):
    for _ in range(600):
        if path.is_file():
            return
        if proc.poll() is not None:
            break
        time.sleep(.1)
    raise RuntimeError("Missing fixture " + path.name)
def stop(proc):
    if proc.poll() is None:
        os.killpg(proc.pid, signal.SIGTERM)
        proc.wait(timeout=10)

with ExitStack() as cleanup:
    if adb("shell","getprop","ro.product.model").strip() != b"SM-F966B": raise RuntimeError("unexpected phone")
    adb("shell","run-as",package,"mkdir","-p","files")
    adb("shell","run-as",package,"test","!","-e","files/Library/Mac/pairs.json")
    env = dict(os.environ, SPARK_USB_NATIVE=str(int(native)), SPARK_USB_FIXTURE=str(fixture), HOME=str(base/"home"),
               CFFIXED_USER_HOME=str(base/"home"), TMPDIR=str(base/"tmp"),
               CLANG_MODULE_CACHE_PATH=str(base/"cache"))
    swift = sp.Popen(["swift","test","--disable-sandbox","--skip-build","--scratch-path",str(base/"build"),
                      "--cache-path",str(base/"cache"),"--filter","USBCableLive"],
                     start_new_session=True,cwd=base/"clients/apple/macOS",env=env,stdout=cleanup.enter_context((fixture/"host.log").open("wb")),stderr=sp.STDOUT)
    cleanup.callback(stop,swift)
    for name in ("link", "approval"):
        cleanup.callback((fixture/name).unlink, missing_ok=True)
    wait_for(fixture/"link",swift)
    port = int((fixture/"port").read_text())
    print("Fixture ready, port", port, flush=True)
    if native:
        adb("wait-for-device")
        if adb("shell","getprop","ro.product.model").strip() != b"SM-F966B":
            raise RuntimeError("unexpected device after switching")
    if aoa:
        if b"tcp:19876" in adb("reverse","--list"):
            raise RuntimeError("Unexpected reverse mapping")
    if aoa and not native:
        log = fixture/"bridge.log"
        bridge = sp.Popen(["/usr/bin/python3", "-Bu", str(pathlib.Path(__file__).with_name("bridge.py")),
                           "--fixture-port",str(port)], env=dict(os.environ,PYTHONPATH=str(base/"lib")),
                          start_new_session=True,stdout=cleanup.enter_context(log.open("wb")),stderr=sp.STDOUT)
        cleanup.callback(stop,bridge)
        for _ in range(100):
            if "AOA ready" in log.read_text():
                break
            if bridge.poll() is not None:
                raise RuntimeError("USB bridge unavailable")
            time.sleep(.1)
        else:
            raise RuntimeError("USB bridge timeout")
    elif not aoa:
        adb("reverse","--no-rebind","tcp:19876","tcp:"+str(port))
        cleanup.callback(adb,"reverse","--remove","tcp:19876")
    link = fixture/"link"
    adb("shell","-T","run-as",package,"sh","-c","'cat > files/pair'",input=link.read_bytes())
    link.unlink()
    inst = sp.Popen(["adb","-d","shell","am","instrument","--user","0","-w","-e","reconnect",str(native).lower(),"-e","accessory",str(aoa).lower(),"-e","class",
                     "dev.sparkcloud.spark2.USBCableTest",package+".test/androidx.test.runner.AndroidJUnitRunner"],
                    start_new_session=True,stdout=cleanup.enter_context((fixture/"device.log").open("wb")),stderr=sp.STDOUT)
    cleanup.callback(stop,inst)
    for _ in range(840):
        if inst.poll() is not None:
            break
        digits = adb("exec-out","run-as",package,"cat","files/approval").strip()
        if len(digits)==4 and digits.isdigit():
            (fixture/"approval").write_bytes(digits)
            break
        time.sleep(.25)
    if native:
        for _ in range(500):
            if inst.poll() is not None:
                break
            if adb("exec-out","run-as",package,"ls","files/disconnect").strip() == b"files/disconnect":
                (fixture/"disconnect").touch()
                wait_for(fixture/"reconnect",swift)
                adb("shell","run-as",package,"touch","files/reconnect")
                break
            time.sleep(.25)
    if inst.wait(timeout=150) != 0: raise RuntimeError("instrumentation failed")
    if "OK (1 test)" not in (fixture/"device.log").read_text(): raise RuntimeError("device failed")
    (fixture/"done").touch()
    if swift.wait(timeout=20) != 0: raise RuntimeError("host failed")
    if native:
        print("IOKit up/down", (fixture/"traffic").read_text())
    elif aoa:
        counts = [line for line in log.read_text().splitlines() if line.startswith("USB bytes")]
        if not counts or int(counts[-1].split()[-2]) <= 1048699: raise RuntimeError("USB traffic missing")
        print(counts[-1])
    print("Passed: approved pairing, three rounds, 2 documents, 1048699 attachment bytes, single upload")
