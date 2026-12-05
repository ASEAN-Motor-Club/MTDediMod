#!/usr/bin/env python3
"""Post a Discord webhook announcement for an MTDediMod release.

Called from the client/server release workflows once the GitHub release has
been created, so the message can link straight at the uploaded zip assets and
quote the matching CHANGELOG.md section.

Webhook URL comes from the DISCORD_CLIENT_RELEASE_WEBHOOK environment variable
(a repository secret) and is never written to disk or logged. A missing secret
is reported as a workflow warning and does not fail the release: the release is
already published by the time this runs.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
import urllib.error
import urllib.request

CHANGELOG = "CHANGELOG.md"

# Discord hard limits (https://discord.com/developers/docs/resources/message)
MAX_CONTENT = 2000
MAX_DESCRIPTION = 4096
MAX_FIELD_VALUE = 1024
MAX_TITLE = 256

SECTION_HEADERS = {"client": "## Client", "server": "## Server"}
TAG_PREFIX = {"client": "client/v", "server": "server/v"}

# (asset suffix, field label, variant) — order is the order in the embed.
VARIANTS = {
    "client": [
        ("player", "Player build (everyone)", "MotorTownClientMod-{version}-player.zip"),
        ("admin", "Admin / RaceCam build", "MotorTownClientMod-{version}-admin.zip"),
    ],
    "server": [
        ("server", "Dedicated server", "MotorTownMods_v{version}.zip"),
    ],
}

COLORS = {"client": 0x3BA55D, "server": 0x5865F2}


def warn(msg: str) -> None:
    print(f"::warning::{msg}")


def extract_changelog(channel: str, version: str) -> str:
    """Return the changelog body for this release, or '' when there is none."""
    try:
        with open(CHANGELOG, encoding="utf-8") as fh:
            text = fh.read()
    except OSError as exc:
        warn(f"cannot read {CHANGELOG}: {exc}")
        return ""

    header = SECTION_HEADERS[channel]
    section_at = text.find(f"\n{header}\n")
    if section_at == -1:
        return ""
    body = text[section_at + len(header) + 2 :]
    # Stop at the next top-level section (e.g. "## Server" after "## Client").
    nxt = re.search(r"^## \S", body, re.MULTILINE)
    if nxt:
        body = body[: nxt.start()]

    heading = re.compile(
        r"^### \[%s%s\]" % (re.escape(TAG_PREFIX[channel]), re.escape(version)), re.MULTILINE
    )
    match = heading.search(body)
    if not match:
        return ""
    # Skip the rest of the heading line (" - 2026-12-04").
    line_end = body.find("\n", match.end())
    body = body[line_end + 1 :] if line_end != -1 else ""
    nxt = re.search(r"^### ", body, re.MULTILINE)
    if nxt:
        body = body[: nxt.start()]
    return body.strip()


def build_payload(repo: str, channel: str, tag: str, version: str, server_name: str) -> dict:
    changelog = extract_changelog(channel, version)
    if not changelog:
        changelog = "_No changelog entry found for this version._"
    if len(changelog) > MAX_DESCRIPTION:
        changelog = changelog[: MAX_DESCRIPTION - 20].rstrip() + "\n\n… _(truncated)_"

    download_base = f"https://github.com/{repo}/releases/download/{tag}/"
    fields = []
    for _, label, pattern in VARIANTS[channel]:
        asset = pattern.format(version=version)
        value = f"[{asset}]({download_base}{asset})"
        fields.append({"name": label[:MAX_TITLE], "value": value[:MAX_FIELD_VALUE], "inline": False})

    title = f"{server_name} v{version}"
    embed = {
        "title": title[:MAX_TITLE],
        "url": f"https://github.com/{repo}/releases/tag/{tag}",
        "description": changelog,
        "color": COLORS[channel],
        "fields": fields,
        "footer": {"text": f"{repo} · {tag}"},
    }
    content = f"**{title}** is out — download links and changelog below."
    return {
        "content": content[:MAX_CONTENT],
        "embeds": [embed],
        "allowed_mentions": {"parse": []},
    }


def post(webhook: str, payload: dict) -> None:
    data = json.dumps(payload).encode()
    req = urllib.request.Request(
        webhook + ("&" if "?" in webhook else "?") + "wait=true",
        data=data,
        headers={
            "Content-Type": "application/json",
            "User-Agent": "MTDediMod-release-notifier",
        },
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=30) as resp:
        body = resp.read().decode(errors="replace")
        print(f"Discord webhook accepted the message (HTTP {resp.status})")
        try:
            msg = json.loads(body)
            print(f"message id: {msg.get('id')} channel: {msg.get('channel_id')}")
        except ValueError:
            pass


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--channel", choices=sorted(SECTION_HEADERS), required=True)
    parser.add_argument("--repo", required=True, help="owner/name")
    parser.add_argument("--tag", required=True, help="release tag, e.g. client/v0.7.0")
    parser.add_argument("--version", required=True, help="release version, e.g. 0.7.0")
    parser.add_argument("--prerelease", action="store_true", help="this release is a prerelease")
    parser.add_argument("--server-name", default=None, help="display name (default derived from channel)")
    parser.add_argument("--dry-run", action="store_true", help="print the payload instead of posting")
    args = parser.parse_args()

    server_name = args.server_name or (
        "MotorTownClientMod" if args.channel == "client" else "MotorTownMods"
    )
    payload = build_payload(args.repo, args.channel, args.tag, args.version, server_name)

    if args.dry_run:
        print(json.dumps(payload, indent=2))
        return 0

    if args.prerelease or os.environ.get("PRERELEASE", "").lower() == "true":
        print("prerelease: not announcing on Discord")
        return 0

    webhook = os.environ.get("DISCORD_CLIENT_RELEASE_WEBHOOK", "").strip()
    if not webhook:
        warn("DISCORD_CLIENT_RELEASE_WEBHOOK is not set — skipping the Discord announcement")
        return 0

    try:
        post(webhook, payload)
    except urllib.error.HTTPError as exc:
        detail = exc.read().decode(errors="replace")[:500]
        # The release is already published; a bad webhook must be visible but
        # must not look like a failed release.
        warn(f"Discord webhook returned HTTP {exc.code}: {detail}")
        return 0
    except Exception as exc:  # noqa: BLE001 - never fail the release over a notification
        warn(f"Discord notification failed: {exc}")
        return 0
    return 0


if __name__ == "__main__":
    sys.exit(main())
