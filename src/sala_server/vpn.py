"""The optional VPN check: is the VPN container saying it is connected?"""

from __future__ import annotations

import httpx


class VpnGuard:
    def __init__(self, status_url: str, api_key: str = "", http: httpx.AsyncClient | None = None) -> None:
        self.status_url = status_url
        self.api_key = api_key
        self.http = http or httpx.AsyncClient(timeout=5)

    async def connected(self) -> bool:
        headers = {"X-API-Key": self.api_key} if self.api_key else {}
        try:
            response = await self.http.get(self.status_url, headers=headers)
        except httpx.HTTPError:
            return False
        if response.status_code != 200:
            return False
        try:
            data = response.json()
        except ValueError:
            return True
        status = str(data.get("status", "running")).lower() if isinstance(data, dict) else "running"
        return status in ("running", "connected", "up")
