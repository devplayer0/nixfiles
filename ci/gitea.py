"""Gitea access for CI jobs, as the repository the job runs in."""

import base64
import json
import os
import subprocess
from itertools import count
from urllib.error import HTTPError
from urllib.parse import urlencode
from urllib.request import Request, urlopen


def api(path: str, *, method: str | None = None, query=None, data=None):
    server = os.environ["GITHUB_SERVER_URL"].rstrip("/")
    repo = os.environ["GITHUB_REPOSITORY"]
    url = f"{server}/api/v1/repos/{repo}/{path}"
    if query is not None:
        url += "?" + urlencode(query)

    headers = {"Authorization": f"token {os.environ['GITEA_TOKEN']}"}
    payload = None
    if data is not None:
        headers["Content-Type"] = "application/json"
        payload = json.dumps(data).encode()

    request = Request(url, data=payload, headers=headers, method=method)

    try:
        with urlopen(request, timeout=30) as response:
            body = response.read()
    except HTTPError as error:
        message = error.read(4096).decode(errors="replace")
        raise RuntimeError(
            f"{request.get_method()} {path} returned HTTP {error.code}: {message}"
        ) from None

    return json.loads(body) if body else None


def find_pull_request(branch: str, base: str, state: str, sort: str | None = None):
    """Return the first PR from `branch` of this repository into `base` in the listing, or None."""
    repo = os.environ["GITHUB_REPOSITORY"]
    query = {"state": state, "base_branch": base, "limit": 50}
    if sort is not None:
        query["sort"] = sort

    for page in count(1):
        pulls = api("pulls", query=query | {"page": page})
        if not pulls:
            return None

        for pull in pulls:
            head = pull["head"]
            if head["ref"] == branch and (head["repo"] or {}).get("full_name") == repo:
                return pull


def close_pull_request(pull, comment: str) -> None:
    """Comment on a PR and close it."""
    api(f"issues/{pull['number']}/comments", data={"body": comment})
    api(f"pulls/{pull['number']}", method="PATCH", data={"state": "closed"})
    print(f"Closed {pull['html_url']}.")


def commit_and_push(paths: list[str], ref: str, previous: str, *message: str) -> None:
    """Commit `paths` as the Actions bot and push HEAD to `ref`, if it is still at `previous`."""
    subprocess.run(["git", "add", "--", *paths], check=True)

    paragraphs = [arg for part in message for arg in ("-m", part)]
    subprocess.run([
        "git", "-c", "user.name=github-actions[bot]",
        "-c", "user.email=github-actions[bot]@users.noreply.github.com",
        "commit", *paragraphs,
    ], check=True)

    # Pass the credential to Git without putting it in the remote URL.
    auth = base64.b64encode(f"oauth2:{os.environ['GITEA_TOKEN']}".encode()).decode()
    subprocess.run([
        "git", "push", f"--force-with-lease={ref}:{previous}", "origin", f"HEAD:{ref}",
    ], check=True, env=os.environ | {
        "GIT_CONFIG_COUNT": "1",
        "GIT_CONFIG_KEY_0": "http.extraHeader",
        "GIT_CONFIG_VALUE_0": f"Authorization: Basic {auth}",
    })
