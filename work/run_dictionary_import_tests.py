"""Cross-process, background-only import checks using native HT exports."""
from contextlib import contextmanager
import hashlib
import json
import os
import subprocess
import time
import uuid

import project
from test_session import TestSession, stop_process


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def input_probe(session):
    return session.compile_probe("dictionary-import-input.dylib", ["dictionary_import_probe.mm"],
                                 libraries=[session.app / "Contents/Frameworks/HaoGouCoreBridge.dylib"])


def call_input(session, probe, mode, pinyin, word, file):
    report = session.root / (uuid.uuid4().hex + ".json")
    result = session.launch([report], probe=probe, timeout=180, environment={
        "HG_IMPORT_REPORT": str(report), "HG_IMPORT_MODE": mode, "HG_IMPORT_BIN": str(file),
        "HG_IMPORT_PINYIN": pinyin, **({"HG_IMPORT_WORD": word} if word else {}),
    })[0]
    require(result.get("ok", True), str(result))
    return result


@contextmanager
def serve(session, probe, fail_sync=False, legacy_for=None, fail_copy=False, rollback=None):
    session.lease()
    report = session.root / (uuid.uuid4().hex + ".json")
    env = dict(os.environ, DYLD_INSERT_LIBRARIES=str(probe), HG_IMPORT_REPORT=str(report))
    lock_report = session.root / (uuid.uuid4().hex + ".json")
    env.update(HG_IMPORT_LOCK_ROOT=str(session.data_root), HG_IMPORT_LOCK_REPORT=str(lock_report))
    if legacy_for:
        env.update(HG_LEGACY_NAME=legacy_for.source_id + ".legacyNotifyFixture",
                   HG_LEGACY_CONTACT=str(legacy_for.root / "legacy-service-contacted"))
    if fail_sync:
        env["HG_IMPORT_FAIL_SYNC"] = str(session.profile / "sgim_gd_usr.bin")
    if fail_copy:
        env["HG_IMPORT_FAIL_COPY"]=str(session.profile / "sgim_gd_usr.bin")
    if rollback:
        env.update(HG_IMPORT_PINYIN="nihao", HG_IMPORT_WORD="倪浩", HG_IMPORT_CHECK_ROLLBACK=str(rollback))
    with (session.root / "dictionary-import-server.log").open("ab") as log:
        process = subprocess.Popen([str(project.executable(session.app))], env=env, stdout=log, stderr=log,
                                   start_new_session=True)
        try:
            deadline = time.monotonic() + 20
            while not report.exists():
                require(process.poll() is None and time.monotonic() < deadline, "HT input server failed to start")
                time.sleep(.05)
            started=json.loads(report.read_text())
            require(started.get("ok") is True, "Startup probe: " + str(started))
            yield lock_report
        finally:
            stop_process(process)


def call_client(session, probe, path, busy=False, connected=True, legacy=False):
    report = session.root / (uuid.uuid4().hex + ".json")
    reply = session.launch([report], preferences=True, probe=probe, timeout=180, environment={
        "HG_IMPORT_REPORT": str(report), "HG_IMPORT_BIN": str(path), "SGOFF_SETTINGS_TAB": "1",
        **({"HG_IMPORT_EXPECT_SOURCE":session.source_id} if connected else {}),
        **({"HG_LEGACY_NAME":session.source_id + ".legacyNotifyFixture"} if legacy else {}),
        **({"HG_BACKUP_GATE":str(session.data_root)} if busy else {})})[0]
    require(reply["main"] and reply["background"], "Callback thread or focus changed")
    require(reply["lock"] and (not connected or reply["mapped"]), "Backup gate or native settings route mismatch: " + str(reply))
    return reply


def run():
    source = TestSession().prepare()
    target = TestSession().prepare()
    src, dst = input_probe(source), input_probe(target)
    client = target.compile_probe("dictionary-import-client.dylib", ["dictionary_import_client_probe.mm"], preferences=True)
    file = source.root / "native-export.bin"
    old_export=target.root / "old.bin"
    old=call_input(target,dst,"fixture","beijing",None,old_export)
    source_client=source.compile_probe("dictionary-import-client.dylib",["dictionary_import_client_probe.mm"],preferences=True)
    blank=source.profile / "sgim_gd_usr.bin"
    initial_blank=blank.read_bytes() if blank.exists() else None
    with serve(source,src,fail_sync=True):
        first_failure=call_client(source,source_client,old_export)
        require(first_failure["code"]==4 and first_failure["error"] and (blank.read_bytes() if blank.exists() else None)==initial_blank,
                "First failed write changed the initial dictionary: "+str(first_failure))
    with serve(source,src):
        first_success=call_client(source,source_client,old_export)
        require(not first_success["error"],"First import into an empty profile failed: "+str(first_success))
    require(call_input(source,src,"check","beijing",old["word"],old_export)["rank"]==0, "First import lost after restart")
    sample=call_input(source,src,"fixture","nihao","倪浩",file)
    live = target.profile / "sgim_gd_usr.bin"
    def digest():
        return hashlib.sha256(live.read_bytes()).hexdigest()

    initial = digest()
    result = {"first_import":first_success,"first_write_failure":first_failure}
    with serve(source, src, legacy_for=target):
        missing = call_client(target, client, file, connected=False, legacy=True)
        require(missing["fixtureOccupied"] and missing["error"], "Missing service accepted import")
        with serve(target,dst):
            bad=target.root / "route-check.bin"
            bad.write_bytes(b"")
            route=call_client(target,client,bad,legacy=True)
            require(route["mapped"] and route["fixtureOccupied"] and route["error"], "Wrong legacy route")
            result["legacy_route"]=route
        require(not (target.root / "legacy-service-contacted").exists(),"Legacy service received an import handshake")
    with serve(target, dst):
        busy=call_client(target, client, file, busy=True)
        require(busy["code"]==3 and busy["error"] and digest()==initial, "Backup did not exclude import")
        result["backup_excludes_import"]=busy
        for name, contents in (("empty", b""), ("truncated", file.read_bytes()[:-1])):
            bad = target.root / (name + ".bin")
            bad.write_bytes(contents)
            reply = call_client(target, client, bad)
            require(reply["code"]==1 and reply["error"] and digest() == initial, name + ": changed original dictionary or reported success")
            result[name] = reply
    baseline=call_input(target,dst,"check","nihao",sample["word"],file)
    require(baseline["rank"]!=0,"Imported candidate was already first")
    for failure in ("fsync","copy"):
        rollback=target.root / ("rollback-" + failure + ".json")
        with serve(target,dst,fail_sync=failure=="fsync",fail_copy=failure=="copy",rollback=rollback) as lock_report:
            reply=call_client(target,client,file)
            require(reply["code"]==4 and reply["error"] and digest()==initial, "Write failure did not preserve original: "+str(reply))
            deadline=time.monotonic()+5
            while not rollback.exists() and time.monotonic()<deadline:
                time.sleep(.02)
            memory=json.loads(rollback.read_text())
            require(memory["composed"] and memory["rank"]==baseline["rank"] and memory["count"]==baseline["count"],
                    "Failed import changed the live dictionary: "+str(memory))
            if failure=="copy":
                require(json.loads(lock_report.read_text())["failed_copies"]>0,"Native fallback copy fault missed")
            result["failed_"+failure]=reply
        require(call_input(target,dst,"check","nihao",sample["word"],file)==baseline,"Rollback lost across restart")
    with serve(target, dst) as lock_report:
        other_hash=hashlib.sha256((source.profile / "sgim_gd_usr.bin").read_bytes()).digest()
        with serve(source,src,legacy_for=target):
            reply=call_client(target,client,file,legacy=True)
            require(reply["fixtureOccupied"] and not reply["error"], "Import failed with legacy owner: "+str(reply))
        require(hashlib.sha256((source.profile / "sgim_gd_usr.bin").read_bytes()).digest()==other_hash and
                not (target.root / "legacy-service-contacted").exists(),"Import reached other service")
        result["success"] = reply
        duplicate=call_client(target,client,file)
        require(not duplicate["error"],"Duplicate import failed")
        observed=json.loads(lock_report.read_text())
        require(observed["main"] and observed["excluded"], "Native import thread or backup exclusion failed")
        result["import_excludes_backup"]=observed
    for pinyin, word in (("nihao",sample["word"]), ("beijing",old["word"])):
        rank = call_input(target, dst, "check", pinyin, word, file)["rank"]
        require(rank == 0, "Learned candidate did not survive restart: " + str((pinyin,rank)))
    large=source.root / "large.bin"
    fixture=call_input(source,src,"large","",None,large)
    require(fixture["generated"]>=1000 and fixture["count"]>=1000, "Large fixture too small: " + str(fixture))
    with serve(target,dst):
        large_reply=call_client(target,client,large)
        require(not large_reply["error"] and large_reply["count"] is None,"Large import: "+str(large_reply))
        result["large"]={**large_reply,"bytes":large.stat().st_size,"source_entries":fixture["count"],"generated_words":fixture["generated"]}
    restart=call_input(target,dst,"check","beijing",old["word"],file)
    require(restart["rank"]==0 and restart["count"]>=fixture["generated"], "Large dictionary not retained")
    result["passed"]=True
    result["level"]="L1"
    return result


if __name__ == "__main__":
    print(json.dumps(run(), ensure_ascii=False, indent=2))
