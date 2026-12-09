import httpx
import pytest
import respx
from asgi_lifespan import LifespanManager

from sala_server.app import create_app
from sala_server.vpn import VpnGuard
from tests.conftest import FakeEngine, FakeJellyfin, FakeTmdb, FakeTorznab, FakeVpn, copy

URL = "http://127.0.0.1:8000/v1/vpn/status"


@respx.mock
@pytest.mark.parametrize(
    ("response", "expected"),
    [
        (httpx.Response(200, json={"status": "running"}), True),
        (httpx.Response(200, json={"status": "stopped"}), False),
        (httpx.Response(401, json={}), False),
        (httpx.Response(200, text="ok"), True),
    ],
)
async def test_guard(response, expected):
    route = respx.get(URL).mock(return_value=response)
    assert await VpnGuard(URL, "segreta").connected() is expected
    assert route.calls[0].request.headers["X-API-Key"] == "segreta"


@respx.mock
async def test_guard_unreachable():
    respx.get(URL).mock(side_effect=httpx.ConnectError("no"))
    assert await VpnGuard(URL).connected() is False


async def test_downloads_pause_while_the_vpn_is_down(settings):
    vpn, engine, torznab = FakeVpn(), FakeEngine(), FakeTorznab()
    app = create_app(
        settings, jellyfin=FakeJellyfin(), tmdb=FakeTmdb(), torznab=torznab, engine=engine, vpn=vpn, start_worker=False
    )
    async with LifespanManager(app):
        transport = httpx.ASGITransport(app=app)
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
            from tests.conftest import Ctx

            ctx = Ctx(app, client, None, None, torznab, engine, None, settings)
            headers = await ctx.login()
            await ctx.setup(headers)
            torznab.copies = [copy("Matrix.1999.ITA.1080p.BluRay-A")]
            rid = (await client.post("/api/v1/requests", json={"tmdbId": 603}, headers=headers)).json()["request"]["id"]
            await ctx.tick(2)
            assert (await client.get("/api/v1/health")).json()["vpn"] == "ok"

            vpn.up = False
            await ctx.tick()
            assert engine.paused is True
            assert (await ctx.get(rid, headers))["message"] == "La VPN è spenta: download in pausa"
            assert (await client.get("/api/v1/health")).json()["vpn"] == "down"

            vpn.up = True
            await ctx.tick()
            assert engine.paused is False
            assert (await client.get("/api/v1/health")).json()["vpn"] == "ok"
