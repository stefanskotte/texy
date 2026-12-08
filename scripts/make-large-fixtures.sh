#!/bin/bash
# Usage: scripts/make-large-fixtures.sh
#
# Writes the large-file fixtures used by the performance checks (docs/perf.md) into build/fixtures/:
#   50mb.log       about 50 MB of log lines, each about 120 characters (deterministic pseudo-random)
#   1m.csv         a header plus 1,000,000 rows of 8 columns
#   longline.txt   one 5 MB line (no line break), for the long-line guard
#   600mb.bin.txt  a sparse 600 MB file (above the 500 MB open limit): takes no disk space
# Existing files are kept; delete build/fixtures to regenerate.
set -euo pipefail
cd "$(dirname "$0")/.."
dir=build/fixtures
mkdir -p "$dir"

if [ ! -f "$dir/50mb.log" ]; then
  awk 'BEGIN {
    srand(17)
    split("INFO INFO INFO DEBUG WARN ERROR", level, " ")
    split("http.server db.pool auth.session cache.redis queue.worker api.gateway scheduler mailer", comp, " ")
    split("request handled|connection acquired|token refreshed|cache miss for key|job finished|upstream responded|retrying after timeout|message delivered", msg, "|")
    bytes = 0; n = 0
    while (bytes < 50 * 1024 * 1024) {
      n++
      line = sprintf("2026-12-08T%02d:%02d:%02d.%03dZ %-5s [%-12s] %s id=%08x user=%06d latency_ms=%04d path=/v1/items/%07d",
        int(rand()*24), int(rand()*60), int(rand()*60), int(rand()*1000),
        level[1 + int(rand()*6)], comp[1 + int(rand()*8)], msg[1 + int(rand()*8)],
        int(rand()*4294967295), int(rand()*1000000), int(rand()*5000), n)
      while (length(line) < 120) line = line " ."
      print line
      bytes += length(line) + 1
    }
  }' > "$dir/50mb.log"
fi

if [ ! -f "$dir/1m.csv" ]; then
  awk 'BEGIN {
    srand(42)
    split("Aarhus Odense Aalborg Esbjerg Randers Kolding Horsens Vejle Roskilde Herning", city, " ")
    print "id,date,city,product,quantity,unit_price,total,status"
    for (i = 1; i <= 1000000; i++) {
      q = 1 + int(rand()*50); p = 1 + int(rand()*100000) / 100
      printf "%d,2026-%02d-%02d,%s,SKU-%05d,%d,%.2f,%.2f,%s\n", i, 1 + int(rand()*12), 1 + int(rand()*28),
        city[1 + int(rand()*10)], int(rand()*100000), q, p, q * p, (rand() < 0.9 ? "shipped" : "pending")
    }
  }' > "$dir/1m.csv"
fi

if [ ! -f "$dir/longline.txt" ]; then
  # 5 MB of words separated by spaces, with no line break at all.
  awk 'BEGIN {
    srand(5)
    split("lorem ipsum dolor sit amet consectetur adipiscing elit sed do eiusmod tempor", w, " ")
    s = ""; while (length(s) < 65536) s = s w[1 + int(rand()*12)] " "
    s = substr(s, 1, 65536)
    for (i = 0; i < 80; i++) printf "%s", s
  }' > "$dir/longline.txt"
fi

if [ ! -f "$dir/600mb.bin.txt" ]; then
  # Sparse: the size check refuses it before any byte is read.
  : > "$dir/600mb.bin.txt"
  truncate -s 600M "$dir/600mb.bin.txt" 2>/dev/null || mkfile -n 600m "$dir/600mb.bin.txt"
fi

ls -l "$dir"
