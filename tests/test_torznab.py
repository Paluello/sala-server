import httpx
import pytest
import respx

from sala_server.clients.torznab import SourceConfig, SourceError, TorznabClient, parse_feed

SOURCE = SourceConfig(id=1, name="Casa", url="http://indexer.local/api", api_key="k")

FEED = b"""<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:torznab="http://torznab.com/schemas/2015/feed">
<channel>
  <item>
    <title>Matrix.1999.ITA.1080p.BluRay.x264-GRP</title>
    <link>http://indexer.local/dl/1.torrent</link>
    <size>8589934592</size>
    <torznab:attr name="seeders" value="412"/>
    <torznab:attr name="peers" value="420"/>
    <torznab:attr name="infohash" value="ABCDEF0123456789ABCDEF0123456789ABCDEF01"/>
  </item>
  <item>
    <title>Matrix.1999.720p.WEBRip</title>
    <link>magnet:?xt=urn:btih:1111111111111111111111111111111111111111&amp;dn=x</link>
    <enclosure url="magnet:?xt=urn:btih:1111111111111111111111111111111111111111" length="1073741824"/>
    <torznab:attr name="seeders" value="3"/>
  </item>
  <item><title></title><link>x</link></item>
</channel>
</rss>"""


def test_parse_feed():
    copies = parse_feed(FEED, SOURCE)
    assert len(copies) == 2
    first, second = copies
    assert first.seeders == 412 and first.size_bytes == 8 * 1024**3
    assert first.infohash == "abcdef0123456789abcdef0123456789abcdef01"
    assert first.source_name == "Casa"
    assert second.infohash == "1" * 40
    assert second.size_bytes == 1024**3


def test_error_feed_and_garbage():
    with pytest.raises(SourceError, match="chiave"):
        parse_feed(b'<error code="100" description="Invalid API Key: chiave sbagliata"/>', SOURCE)
    with pytest.raises(SourceError):
        parse_feed(b"<html>nope", SOURCE)


def test_entities_are_refused():
    bomb = (
        b'<?xml version="1.0"?><!DOCTYPE r [<!ENTITY a "aaaa">]>'
        b"<rss><channel><item><title>&a;</title></item></channel></rss>"
    )
    with pytest.raises(Exception):  # noqa: B017
        parse_feed(bomb, SOURCE)


@respx.mock
async def test_search_by_imdb_then_title():
    route = respx.get("http://indexer.local/api").mock(
        side_effect=[httpx.Response(200, content=b"<rss><channel></channel></rss>"), httpx.Response(200, content=FEED)]
    )
    client = TorznabClient()
    copies = await client.search_movie(SOURCE, imdb_id="tt0133093", title="The Matrix", year=1999)
    assert len(copies) == 2
    first, second = (call.request.url.params for call in route.calls)
    assert first["t"] == "movie" and first["imdbid"] == "tt0133093" and first["apikey"] == "k"
    assert second["t"] == "search" and second["q"] == "The Matrix 1999"


@respx.mock
async def test_search_all_collects_errors():
    respx.get("http://indexer.local/api").mock(return_value=httpx.Response(200, content=FEED))
    respx.get("http://down.local/api").mock(side_effect=httpx.ConnectError("no"))
    copies, errors = await TorznabClient().search_all(
        [SOURCE, SourceConfig(id=2, name="Spenta", url="http://down.local/api")],
        imdb_id=None,
        title="Matrix",
        year=1999,
    )
    assert len(copies) == 2
    assert errors == {"Spenta": "La fonte non risponde"}


@respx.mock
async def test_search_also_by_the_local_title():
    local = FEED.replace(b"Matrix.1999.ITA", b"Il.Cavaliere.Oscuro.2008.ITA.ENG").replace(b"ABCDEF01", b"ABCDEF02")
    respx.get("http://indexer.local/api", params={"t": "movie"}).mock(return_value=httpx.Response(200, content=FEED))
    search = respx.get("http://indexer.local/api", params={"t": "search"}).mock(
        return_value=httpx.Response(200, content=local)
    )
    copies = await TorznabClient().search_movie(
        SOURCE, imdb_id="tt0468569", title="The Dark Knight", year=2008, local_title="Il cavaliere oscuro"
    )
    assert search.calls.last.request.url.params["q"] == "Il cavaliere oscuro 2008"
    # From the search by title only the copy with that title stays, not everything the source sent.
    assert [c.title for c in copies][2:] == ["Il.Cavaliere.Oscuro.2008.ITA.ENG.1080p.BluRay.x264-GRP"]

    search.mock(side_effect=httpx.ConnectError("no"))  # the extra search may fail without losing the others
    copies = await TorznabClient().search_movie(
        SOURCE, imdb_id="tt0468569", title="The Dark Knight", year=2008, local_title="Il cavaliere oscuro"
    )
    assert len(copies) == 2


@respx.mock
async def test_same_title_is_searched_once():
    route = respx.get("http://indexer.local/api").mock(return_value=httpx.Response(200, content=FEED))
    await TorznabClient().search_movie(SOURCE, imdb_id=None, title="Amélie", year=2001, local_title="Amelie")
    assert route.call_count == 1
