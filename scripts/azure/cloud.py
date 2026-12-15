"""Minimal fixed-endpoint clients for a VM with a system-assigned identity."""

import json
import re
import time
from email.utils import formatdate, parsedate_to_datetime
from functools import cache
from pathlib import Path
from urllib.error import HTTPError
from urllib.parse import urlencode
from urllib.request import HTTPRedirectHandler, ProxyHandler, Request, build_opener

from contract import TARGETS, require


class NoRedirect(HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


CLIENT = build_opener(ProxyHandler({}), NoRedirect())
STORAGE = "https://storage.azure.com/"
VAULT = "https://vault.azure.net"
TOKENS = {}


@cache
def settings():
    return json.loads(Path("/etc/fairbooru.json").read_bytes())


def token(resource):
    if TOKENS.get(resource, (0,))[0] < time.time() + 180:
        query = urlencode({"api-version": "2018-02-01", "resource": resource})
        url = "http://169.254.169.254/metadata/identity/oauth2/token?" + query
        with CLIENT.open(Request(url, headers={"Metadata": "true"}), timeout=10) as response:
            data = json.load(response)
            TOKENS[resource] = (int(data["expires_on"]), data["access_token"])
    return TOKENS[resource][1]


def secret(target, name):
    vault = settings()[TARGETS[target] + "VaultName"]
    require(re.fullmatch("[a-z0-9-]{3,24}", vault) and re.fullmatch("[a-z0-9-]+", name))
    url = f"https://{vault}.vault.azure.net/secrets/{name}?api-version=7.4"
    with CLIENT.open(Request(url, headers={"Authorization": "Bearer " + token(VAULT)}),
                     timeout=15) as response:
        return json.load(response)["value"]


def blob(container, name, source=None, length=None):
    account = settings()["storageAccountName"]
    require(re.fullmatch("[a-z0-9]{3,24}", account))
    require(re.fullmatch("(dev|prod)-(status|releases|backups|config)", container))
    require(re.fullmatch("[a-zA-Z0-9_./:-]+", name) and ".." not in name)
    url = f"https://{account}.blob.core.windows.net/{container}/{name}"
    headers = {"x-ms-version": "2023-11-03", "x-ms-date": formatdate(usegmt=True),
               "Authorization": "Bearer " + token(STORAGE)}
    method = "GET"
    if source is not None:
        headers.update({"Content-Length": str(length), "x-ms-blob-type": "BlockBlob"})
        method = "PUT"
    return CLIENT.open(Request(url, data=source, headers=headers, method=method), timeout=90)


def put_blob(container, name, data):
    if isinstance(data, Path):
        with data.open("rb") as source, blob(container, name, source, data.stat().st_size):
            pass
    else:
        with blob(container, name, data, len(data)):
            pass


def read_blob(container, name, optional=False, max_age=None):
    try:
        with blob(container, name) as response:
            if max_age is not None:
                modified = parsedate_to_datetime(response.headers["Last-Modified"]).timestamp()
                if not -60 <= time.time() - modified <= max_age:
                    return None
            data = response.read(65537)
            require(len(data) <= 65536)
            return data.decode("utf-8")
    except HTTPError as exc:
        if exc.code == 404 and optional:
            return None
        raise


def download(container, name, path):
    with blob(container, name) as source, path.open("xb") as dest:
        size = int(source.headers["Content-Length"])
        require(0 < size <= 3 * 1024**3)
        while chunk := source.read(1024**2):
            dest.write(chunk)
            require(dest.tell() <= size)
        require(dest.tell() == size)
