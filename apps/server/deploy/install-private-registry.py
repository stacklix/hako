#!/usr/bin/env python3
"""Install a private Distribution registry behind an existing Sora Caddy site."""

import argparse
import base64
import fcntl
import getpass
import hashlib
import http.client
import json
import os
from pathlib import Path
import re
import secrets
import shutil
import socket
import ssl
import subprocess
import sys
import tempfile
import time
import warnings


REGISTRY_API_HEADER = "Docker-Distribution-API-Version"
REGISTRY_MARKER = "# Sora private registry"


def arguments():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--site", required=True, help="existing HTTPS hostname in the Caddyfile")
    parser.add_argument("--caddyfile", required=True, type=Path)
    parser.add_argument("--directory", required=True, type=Path, help="private registry state directory")
    parser.add_argument("--registry-port", required=True, type=int, help="free host loopback TCP port")
    parser.add_argument("--username", default="deploy")
    parser.add_argument("--caddy-service", default="caddy", help="systemd service to reload")
    args = parser.parse_args()
    labels = args.site.split(".")
    if len(labels) < 2 or len(args.site) > 253 or any(
        not re.fullmatch(r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?", label) for label in labels
    ):
        parser.error("--site must be a hostname without a scheme, port, or path")
    if not 1024 <= args.registry_port <= 65535:
        parser.error("--registry-port must be between 1024 and 65535")
    if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_.-]{0,63}", args.username):
        parser.error("--username must contain only letters, digits, dots, underscores, or hyphens")
    if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9_.@-]*", args.caddy_service):
        parser.error("--caddy-service must be a systemd service name")
    return args


def caddy_config(original, site, port):
    text = original.decode("utf-8")
    site_header = re.compile(
        rf"^(?:https://)?{re.escape(site)}[ \t]+\{{[ \t]*(?:#[^\r\n]*)?(\r?\n)", re.M | re.I,
    )
    matches = list(site_header.finditer(text))
    if len(matches) != 1:
        raise ValueError("Expected one existing site block headed by the supplied hostname in this Caddyfile")
    insert_at = matches[0].end()
    route = (
        f"\t{REGISTRY_MARKER}\n"
        "\t@sora_registry path /v2 /v2/*\n"
        "\thandle @sora_registry {\n"
        f"\t\treverse_proxy 127.0.0.1:{port}\n"
        "\t}\n"
        f"\t{REGISTRY_MARKER} end\n"
    ).replace("\n", matches[0][1])
    if text[insert_at:].startswith(route):
        return original
    if REGISTRY_MARKER in text or "@sora_registry" in text:
        raise ValueError("The Caddyfile already has a registry block with different settings")
    return (text[:insert_at] + route + text[insert_at:]).encode("utf-8")


def compose_config(port):
    return f"""services:
  registry:
    image: registry:3
    restart: unless-stopped
    ports:
      - "127.0.0.1:{port}:5000"
    environment:
      REGISTRY_AUTH: htpasswd
      REGISTRY_AUTH_HTPASSWD_REALM: Private Registry
      REGISTRY_AUTH_HTPASSWD_PATH: /auth/htpasswd
      REGISTRY_HTTP_RELATIVEURLS: "true"
    env_file: ./registry.env
    volumes:
      - ./auth:/auth:ro
      - registry-data:/var/lib/registry

volumes:
  registry-data:
""".encode("utf-8")


def write_new(path, contents):
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "wb") as file:
        file.write(contents)


def request(path, port, *, site=None, auth=None):
    client = http.client.HTTPConnection("127.0.0.1", port, timeout=5)
    headers = {}
    if auth is not None:
        headers["Authorization"] = auth
    try:
        if site is not None:
            headers["Host"] = site
            with socket.create_connection(("127.0.0.1", port), timeout=5) as raw_socket:
                client.sock = ssl.create_default_context().wrap_socket(raw_socket, server_hostname=site)
                client.request("GET", path, headers=headers)
                with client.getresponse() as response:
                    return response.status, response.getheader(REGISTRY_API_HEADER), response.read(4096)
        client.request("GET", path, headers=headers)
        with client.getresponse() as response:
            return response.status, response.getheader(REGISTRY_API_HEADER), response.read(4096)
    finally:
        client.close()


def sora_version(site):
    status, _, body = request("/api/v1/version", 443, site=site)
    if status != 200:
        raise ValueError(f"Sora version endpoint returned HTTP {status}")
    result = json.loads(body)
    version = result.get("serverVersion") if isinstance(result, dict) else None
    if not isinstance(version, str) or not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version):
        raise ValueError("The version endpoint did not return a Sora release version")
    return version


def verify_registry(port, auth, *, site=None):
    status, api, _ = request("/v2/", port, site=site)
    if (status, api) != (401, "registry/2.0"):
        raise ValueError(f"Registry must reject anonymous access. Got HTTP {status}, API {api!r}")
    status, api, _ = request("/v2/", port, site=site, auth=auth)
    if (status, api) != (200, "registry/2.0"):
        raise ValueError(f"Registry login did not succeed. Got HTTP {status}. Check the username and password")


def start_registry(args):
    directory = args.directory.resolve()
    auth_dir = directory / "auth"
    password_file = auth_dir / "htpasswd"
    compose_file = directory / "compose.yaml"
    env_file = directory / "registry.env"
    for path in (auth_dir, password_file, compose_file, env_file):
        if path.is_symlink():
            raise ValueError(f"Registry state may not be a symbolic link: {path}")
    expected = compose_config(args.registry_port)
    if compose_file.exists() and compose_file.read_bytes() != expected:
        raise ValueError(f"Registry Compose file already exists with a different configuration: {compose_file}")

    # Treat a missing terminal as an error instead of allowing getpass to echo input.
    with warnings.catch_warnings():
        warnings.simplefilter("error", getpass.GetPassWarning)
        password = getpass.getpass(f"Registry password for {args.username}: ")
        if not password or len(password.encode("utf-8")) > 72:
            raise ValueError("Use a nonempty password of at most 72 UTF-8 bytes (bcrypt)")
        if not password_file.exists():
            if password != getpass.getpass("Repeat registry password: "):
                raise ValueError("Passwords do not match")
            auth_dir.mkdir(mode=0o700, exist_ok=True)
            entry = subprocess.run(
                ["docker", "run", "--rm", "-i", "--entrypoint", "htpasswd", "httpd:2", "-Bin", args.username],
                input=password.encode("utf-8") + b"\n", stdout=subprocess.PIPE, check=True,
            ).stdout.strip()
            if not entry.startswith(args.username.encode("ascii") + b":$2"):
                raise ValueError("htpasswd did not produce a bcrypt credential")
            write_new(password_file, entry + b"\n")

    if not env_file.exists():
        write_new(env_file, f"REGISTRY_HTTP_SECRET={secrets.token_hex(32)}\n".encode("ascii"))
    if not compose_file.exists():
        write_new(compose_file, expected)
    project = "sora-registry-" + hashlib.sha256(os.fsencode(directory)).hexdigest()[:12]
    subprocess.run(
        ["docker", "compose", "-p", project, "-f", str(compose_file), "up", "-d", "--no-recreate"], check=True,
    )

    encoded = base64.b64encode(f"{args.username}:{password}".encode("utf-8")).decode("ascii")
    auth = "Basic " + encoded
    for _ in range(15):
        try:
            verify_registry(args.registry_port, auth)
            return auth
        except (OSError, http.client.HTTPException):
            time.sleep(1)
    verify_registry(args.registry_port, auth)
    return auth


def stage_config(caddyfile, contents):
    with tempfile.NamedTemporaryFile(dir=caddyfile.parent, prefix=".sora-caddy-", delete=False) as file:
        staged = Path(file.name)
        try:
            file.write(contents)
            source = caddyfile.stat()
            os.chown(staged, source.st_uid, source.st_gid)
            shutil.copystat(caddyfile, staged)
            return staged
        except BaseException:
            staged.unlink(missing_ok=True)
            raise


def configure_caddy(args, original, updated, verify, start):
    caddyfile = args.caddyfile
    reload_service = ["systemctl", "reload", args.caddy_service]
    if original == updated:
        verify(start())
        return

    staged = stage_config(caddyfile, updated)
    try:
        subprocess.run(["caddy", "validate", "--config", str(staged), "--adapter", "caddyfile"], check=True)
        auth = start()
        backup = args.directory / f"Caddyfile.before-registry-{secrets.token_hex(8)}"
        write_new(backup, original)
        print(f"Caddyfile backup: {backup}", flush=True)
        if caddyfile.read_bytes() != original:
            raise ValueError("The Caddyfile changed during installation. Run the script again against the new file")
        os.replace(staged, caddyfile)
        try:
            subprocess.run(reload_service, check=True)
            verify(auth)
        except (Exception, KeyboardInterrupt):
            if caddyfile.read_bytes() != updated:
                raise ValueError(f"The Caddyfile was edited after installation. Inspect it and the backup at {backup}")
            restore = stage_config(caddyfile, original)
            try:
                os.replace(restore, caddyfile)
                subprocess.run(reload_service, check=True)
                print("Restored the original Caddyfile", file=sys.stderr)
            except (OSError, subprocess.CalledProcessError) as error:
                raise ValueError(f"Caddy rollback encountered an error. Check the service and backup at {backup}") from error
            finally:
                restore.unlink(missing_ok=True)
            raise
    finally:
        staged.unlink(missing_ok=True)


def install(args):
    if os.geteuid() != 0:
        raise ValueError("Run this script with sudo on the ECS host")
    for command in ("docker", "caddy", "systemctl"):
        if not shutil.which(command):
            raise ValueError(f"Required command not found: {command}")
    subprocess.run(["docker", "compose", "version", "--short"], check=True, stdout=subprocess.DEVNULL)
    subprocess.run(["systemctl", "is-active", "--quiet", args.caddy_service], check=True)
    args.caddyfile = args.caddyfile.resolve(strict=True)
    args.directory = args.directory.resolve()
    if not args.caddyfile.is_file():
        raise ValueError("The Caddyfile must be an existing regular file")
    args.directory.mkdir(parents=True, mode=0o700, exist_ok=True)
    if args.directory.stat().st_uid != 0 or args.directory.stat().st_mode & 0o077:
        raise ValueError("The registry directory must be owned by root and have mode 0700")
    # Lock the registry state and the shared Caddyfile independently.
    with (args.directory / ".install.lock").open("a") as state_lock, args.caddyfile.with_name(
        f".{args.caddyfile.name}.registry.lock"
    ).open("a") as caddy_lock:
        for lock in (state_lock, caddy_lock):
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        original = args.caddyfile.read_bytes()
        updated = caddy_config(original, args.site, args.registry_port)
        version = sora_version(args.site)
        if original != updated:
            status, _api, _body = request("/v2/", 443, site=args.site)
            if status != 404:
                raise ValueError(f"Existing /v2/ returned HTTP {status}. Check for a conflicting route")

        def verify(auth):
            verify_registry(443, auth, site=args.site)
            if sora_version(args.site) != version:
                raise ValueError("Sora version changed during the Caddy reload")

        configure_caddy(args, original, updated, verify, lambda: start_registry(args))
    print(f"Registry ready at https://{args.site}/v2/ (anonymous 401, authenticated 200)")
    print(f"Sora version {version} verified. Log in with: docker login {args.site} --username {args.username}")


if __name__ == "__main__":
    try:
        install(arguments())
    except KeyboardInterrupt:
        sys.exit("Installation interrupted")
    except (ValueError, OSError, http.client.HTTPException, subprocess.CalledProcessError, getpass.GetPassWarning) as error:
        sys.exit(f"Installation failed: {error}")
