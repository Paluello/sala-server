# Fase 0: prova dei player con i film veri

Obiettivo: scegliere i player delle app (VLCKit o player di sistema su Mac/iPad, Media3 + ffmpeg su Android TV)
provando la riproduzione diretta di 3-4 film veri: un 4K HDR HEVC, un MKV con audio DTS o TrueHD, uno con
sottotitoli grafici (PGS).

## 1. Elenco dei formati (sul NAS, via SSH)

Usa il ffprobe che c'è già nel container di Jellyfin e non tocca i file (li legge soltanto):

```sh
docker exec jellyfin sh -c '
P=$(command -v ffprobe || echo /usr/lib/jellyfin-ffmpeg/ffprobe)
find /media/film -type f \( -iname "*.mkv" -o -iname "*.mp4" -o -iname "*.m2ts" -o -iname "*.avi" \) -size +300M |
while read -r f; do
  v=$($P -v error -select_streams v:0 -show_entries stream=codec_name,width,color_transfer -of csv=p=0 "$f" | head -1)
  a=$($P -v error -select_streams a -show_entries stream=codec_name -of csv=p=0 "$f" | sort -u | tr "\n" " ")
  s=$($P -v error -select_streams s -show_entries stream=codec_name -of csv=p=0 "$f" | sort -u | tr "\n" " ")
  echo "$f|$v|$a|$s"
done' > ~/sala-formati.txt; wc -l ~/sala-formati.txt
```

Poi i candidati per la prova:

```sh
echo "--- 4K HDR";      grep -E '\|hevc,3840,(smpte2084|arib-std-b67)' ~/sala-formati.txt | head -3
echo "--- DTS/TrueHD";  grep -E '\|[^|]*\|[^|]*(dts|truehd)' ~/sala-formati.txt | head -3
echo "--- PGS";         grep 'hdmv_pgs_subtitle' ~/sala-formati.txt | head -3
echo "--- riepilogo video"; cut -d'|' -f2 ~/sala-formati.txt | cut -d, -f1,2 | sort | uniq -c | sort -rn | head
echo "--- riepilogo audio"; cut -d'|' -f3 ~/sala-formati.txt | tr ' ' '\n' | grep . | sort | uniq -c | sort -rn
```

## 2. La prova

Con i file scelti: un'app di prova SwiftUI (Mac e iPad) con due player, AVPlayer e VLCKit, che legge il file
diretto da Jellyfin (`/Videos/{id}/stream?static=true`), e la stessa cosa su Android TV con Media3. Per ogni
file e dispositivo si annota: parte? scatti? audio giusto? sottotitoli visibili? HDR? Il risultato decide i player.
