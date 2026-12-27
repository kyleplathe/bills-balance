#!/usr/bin/env python3
"""Run bill deletion tests in a disposable local PostgreSQL cluster."""
import glob
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
FIXTURE = ROOT / "supabase/tests/fixtures/bill_deletions_schema.sql"
MIGRATION = ROOT / "supabase/migrations/20261227133100_permanent_bill_deletions.sql"
TESTS = ROOT / "supabase/tests/permanent_bill_deletions.sql"

USER = "20000000-0000-4000-8000-000000000001"
AFFIRM = "5240a2d1-a665-4a8d-9f13-aa9081209dbe"
DRIFT = "b16a15e2-0b41-415e-a62e-36a1476eeda1"


def binary(name):
    found = shutil.which(name)
    if found:
        return found
    candidates = sorted(glob.glob(f"/usr/lib/postgresql/*/bin/{name}"), reverse=True)
    if candidates:
        return candidates[0]
    raise SystemExit(f"{name} not found; install PostgreSQL or add it to PATH")


def main():
    temp = Path(tempfile.mkdtemp(prefix="bill-deletions-"))
    data = temp / "data"
    pg_ctl = binary("pg_ctl")
    started = False
    port = "55441"

    def command(db="postgres"):
        return [binary("psql"), "-X", "-h", str(temp), "-p", port, "-U", "postgres",
                "-d", db, "-v", "ON_ERROR_STOP=1", "-q", "-At"]

    def sql(db, text, check=True):
        result = subprocess.run(command(db), input=text, text=True, capture_output=True)
        if check and result.returncode:
            raise RuntimeError(result.stdout + result.stderr)
        return result

    def file(db, path):
        return sql(db, path.read_text())

    def value(db, text):
        return sql(db, text).stdout.strip()

    def check(condition, message):
        if not condition:
            raise AssertionError(message)

    auth = f"set role authenticated; set request.jwt.claim.sub = '{USER}';\n"

    def start(db, text):
        process = subprocess.Popen(command(db), stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE, text=True)
        process.stdin.write(text)
        process.stdin.close()
        process.stdin = None
        return process

    def wait_for(db, query, message):
        for _ in range(100):
            if value(db, query) == "t":
                return
            time.sleep(0.05)
        raise AssertionError(message)

    try:
        subprocess.run([binary("initdb"), "-D", str(data), "-U", "postgres", "-A", "trust"],
                       check=True, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        subprocess.run([pg_ctl, "-D", str(data), "-o",
                        f"-p {port} -k {temp} -c listen_addresses='' -c deadlock_timeout='200ms'",
                        "-l", str(temp / "postgres.log"), "-w", "start"],
                       check=True, stdout=subprocess.DEVNULL)
        started = True

        sql("postgres", "create database fresh;")
        file("fresh", FIXTURE)
        file("fresh", MIGRATION)
        check(value("fresh", "select count(*) from public.bill_series_deletions;") == "0",
              "fresh database backfill")
        print("PASS: migration on a fresh database")
        file("fresh", TESTS)
        print("PASS: bill deletion SQL tests")

        sql("postgres", "create database backfill;")
        file("backfill", FIXTURE)
        sql("backfill", f"""
        insert into auth.users values ('{USER}');
        insert into public.bills(id,user_id,name,amount,due_day,is_paid,recurrence_type,recurrence_interval,series_id)
        values
          ('30000000-0000-4000-8000-000000000001','{USER}','Affirm.com',31.14,'2026-12-16',true,'monthly',1,'{AFFIRM}'),
          ('30000000-0000-4000-8000-000000000002','{USER}','Drift',15.95,'2026-12-07',true,'none',0,'{DRIFT}'),
          ('30000000-0000-4000-8000-000000000003','{USER}','Affirm - Delta Air',45.61,'2027-01-11',false,'monthly',1,'75e2984e-0aa5-4761-a258-13c72a6947ee'),
          ('30000000-0000-4000-8000-000000000004','{USER}','Affirm - iPad Rehab',301.36,'2027-01-11',false,'monthly',1,'cdeacdf5-4979-4b2e-ae2c-05cdb7b131a0'),
          ('30000000-0000-4000-8000-000000000005','{USER}','Cherry - Linden Hills Dentistry',58.15,'2027-01-16',false,'monthly',1,'93ef18cd-5575-49f6-b948-cdd3f0305899'),
          ('30000000-0000-4000-8000-000000000006','{USER}','Drift',15.95,'2027-01-07',false,'monthly',1,'{DRIFT}');
        create table public.before_active as
          select * from public.bills where id >= '30000000-0000-4000-8000-000000000003'
            and id <= '30000000-0000-4000-8000-000000000005';
        """)
        file("backfill", MIGRATION)
        check(value("backfill", f"""
          select count(distinct (series_id,due_day)) from public.bill_series_deletions
          where user_id='{USER}' and deletion_type='end_series'
            and ((series_id='{AFFIRM}' and due_day='2027-01-16')
              or (series_id='{DRIFT}' and due_day='2027-01-07'));
        """) == "2", "backfill markers")
        check(value("backfill", "select count(*) from public.bill_series_deletions;") == "4",
              "backfill maps only retained target bills")
        check(value("backfill", """
          select count(*) from (
            (select to_jsonb(b) from public.bills b join public.before_active a using(id)
             except select to_jsonb(a) from public.before_active a)
          ) changed;
        """) == "0", "active loans unchanged")
        check(value("backfill", "select count(*) from public.before_active a join public.bills b using(id);") == "3",
              "active loans remain")
        check(value("backfill", f"""
          select count(*) from public.bills
          where series_id in ('{AFFIRM}','{DRIFT}') and is_paid and recurrence_type='none';
        """) == "2", "backfill preserves paid history")
        check(value("backfill", "select count(*) from public.bills where id='30000000-0000-4000-8000-000000000006';") == "0",
              "backfill removes returned unpaid bill")

        for series, day, name in [
            (AFFIRM, "2027-01-16", "Affirm.com"),
            (DRIFT, "2027-01-07", "Drift"),
        ]:
            result = sql("backfill", auth + f"""
              insert into public.bills(id,user_id,name,amount,due_day,series_id,recurrence_type,recurrence_interval)
              values(gen_random_uuid(),'{USER}','{name}',1,'{day}','{series}','monthly',1);
            """, check=False)
            check(result.returncode != 0 and "bill_series_ended" in result.stderr,
                  f"backfill blocks {name}")

        sql("backfill", auth + f"""
          insert into public.bills(id,user_id,name,amount,due_day,series_id,recurrence_type,recurrence_interval)
          values
          (gen_random_uuid(),'{USER}','Affirm - Delta Air',45.61,'2027-02-11','75e2984e-0aa5-4761-a258-13c72a6947ee','monthly',1),
          (gen_random_uuid(),'{USER}','Affirm - iPad Rehab',301.36,'2027-02-11','cdeacdf5-4979-4b2e-ae2c-05cdb7b131a0','monthly',1),
          (gen_random_uuid(),'{USER}','Cherry - Linden Hills Dentistry',58.15,'2027-02-16','93ef18cd-5575-49f6-b948-cdd3f0305899','monthly',1);
        """)
        print("PASS: backfill and active loan series")

        # Deletion holds the lock first; a concurrent generated occurrence waits
        # and is then rejected.
        series = "40000000-0000-4000-8000-000000000001"
        first = "40000000-0000-4000-8000-000000000002"
        sql("backfill", f"""
          insert into public.bills(id,user_id,name,amount,due_day,series_id,recurrence_type,recurrence_interval)
          values('{first}','{USER}','Concurrent',10,'2027-03-01','{series}','monthly',1);
        """)
        waiting = "select exists(select 1 from pg_locks where locktype='advisory' and not granted);"

        def hold(text):
            p = start("backfill", auth + "begin;\n" + text + "\nselect pg_sleep(1);\ncommit;\n")
            wait_for("backfill",
                     "select exists(select 1 from pg_locks where locktype='advisory' and granted);",
                     "first transaction acquired lock")
            return p

        p1 = hold(f"select public.end_bill_series('{first}');")
        p2 = sql("backfill", auth + f"""
          insert into public.bills(id,user_id,name,amount,due_day,series_id,recurrence_type,recurrence_interval)
          values(gen_random_uuid(),'{USER}','Concurrent',10,'2027-04-01','{series}','monthly',1);
        """, check=False)
        out1, err1 = p1.communicate(timeout=10)
        check(p1.returncode == 0, "ending transaction failed: " + err1)
        check(p2.returncode != 0 and "bill_series_ended" in p2.stderr,
              "concurrent generation after ending: " + p2.stderr)

        # Generation holds the lock first; deletion waits and removes the new row.
        series2 = "50000000-0000-4000-8000-000000000001"
        second = "50000000-0000-4000-8000-000000000002"
        sql("backfill", f"""
          insert into public.bills(id,user_id,name,amount,due_day,series_id,recurrence_type,recurrence_interval)
          values('{second}','{USER}','Concurrent 2',10,'2027-03-01','{series2}','monthly',1);
        """)
        p1 = hold(f"""
          insert into public.bills(id,user_id,name,amount,due_day,series_id,recurrence_type,recurrence_interval)
          values(gen_random_uuid(),'{USER}','Concurrent 2',10,'2027-04-01','{series2}','monthly',1);
        """)
        p2 = start("backfill", auth + f"select public.end_bill_series('{second}');")
        wait_for("backfill", waiting, "ending transaction waits for generation")
        _, err1 = p1.communicate(timeout=10)
        _, err2 = p2.communicate(timeout=10)
        check(p1.returncode == 0 and p2.returncode == 0, "generation then ending: " + err1 + err2)
        check(value("backfill", f"select count(*) from public.bills where series_id='{series2}';") == "0",
              "ending removes concurrently generated bill")

        # A direct update waits before locking its row, so ending the series can
        # finish without a deadlock.
        series3 = "60000000-0000-4000-8000-000000000001"
        third = "60000000-0000-4000-8000-000000000002"
        sql("backfill", f"""
          insert into public.bills(id,user_id,name,amount,due_day,series_id,recurrence_type,recurrence_interval)
          values('{third}','{USER}','Concurrent 3',10,'2027-03-01','{series3}','monthly',1);
        """)
        p1 = hold(f"select private.lock_bill_user('{USER}');")
        p2 = start("backfill", auth + f"update public.bills set notes='stale', updated_at=clock_timestamp() where id='{third}';")
        wait_for("backfill", waiting, "update waits for lock")
        # The waiting update must not already hold the bill row.
        sql("backfill", f"begin; select 1 from public.bills where id='{third}' for update nowait; rollback;")
        _, err1 = p1.communicate(timeout=10)
        _, err2 = p2.communicate(timeout=10)
        check(p1.returncode == 0 and p2.returncode == 0, "waiting update: " + err1 + err2)

        # Concurrent deletion of the same bill and recreation by ID.
        p1 = hold(f"select public.skip_bill_occurrence('{third}');")
        p2 = sql("backfill", auth + f"""
          insert into public.bills(id,user_id,name,amount,due_day,updated_at)
          values('{third}','{USER}','Concurrent 3',10,'2027-03-01',clock_timestamp())
          on conflict(id) do update set notes='restored';
        """, check=False)
        _, err1 = p1.communicate(timeout=10)
        check(p1.returncode == 0, "skip transaction: " + err1)
        check(p2.returncode != 0 and "bill_deleted" in p2.stderr,
              "concurrent upsert after deletion: " + p2.stderr)
        print("PASS: concurrent generation, deletion, update, and upsert")
    finally:
        if started:
            subprocess.run([pg_ctl, "-D", str(data), "-m", "immediate", "-w", "stop"],
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        shutil.rmtree(temp, ignore_errors=True)


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        print(f"FAIL: {error}", file=sys.stderr)
        sys.exit(1)
