"""Provision the single-purpose PostgREST password without putting it in argv or files."""
import base64
import json
import secrets
import subprocess
import sys

KUBE = ["kubectl", "--context", "admin@aof-k8s", "-n", "observability"]
NAME = "aof-play-gateway"


def read(*args):
    return subprocess.check_output(KUBE + list(args)).decode().strip()


def main():
    if read("get", "secret", NAME, "--ignore-not-found", "-o", "name"):
        sys.exit("Gateway already provisioned. Refusing to replace a credential.")
    primary = read("get", "cluster", "aof-stats-db", "-o", "jsonpath={.status.currentPrimary}")
    psql = ["exec", "-i", primary, "-c", "postgres", "--", "psql", "-XqAt",
            "-v", "ON_ERROR_STOP=1", "-d", "mobile_stats"]
    check = """SELECT count(*) FROM pg_roles WHERE rolname='play_gateway' AND rolcanlogin AND NOT rolsuper
       AND NOT rolcreaterole AND NOT rolcreatedb AND NOT rolbypassrls AND NOT rolinherit
       AND NOT EXISTS(SELECT FROM pg_auth_members WHERE member=pg_roles.oid)
       AND NOT EXISTS(SELECT FROM pg_authid WHERE oid=pg_roles.oid AND rolpassword IS NOT NULL)
       AND to_regnamespace('play_signal') IS NOT NULL AND NOT pg_is_in_recovery()"""
    if read(*psql, "-c", check) != "1":
        sys.exit("Expected a fresh isolated play_gateway role on the reporting primary")
    password = secrets.token_urlsafe(36)
    # psql hashes locally before issuing ALTER ROLE. Keep stdin for the two prompts.
    subprocess.run(KUBE + psql + ["-c", r"\password play_gateway"], check=True,
                   input=((password+"\n")*2).encode(), stdout=subprocess.DEVNULL)
    secret = dict(apiVersion="v1", kind="Secret", metadata=dict(name=NAME),
                  type="Opaque", data={"password": base64.b64encode(password.encode()).decode()})
    subprocess.run(KUBE + ["create", "-f", "-"], input=json.dumps(secret).encode(), check=True)


if __name__ == "__main__":
    main()
