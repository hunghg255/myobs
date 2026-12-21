#!/bin/sh
# Every file is at most 600 lines, as in myzig (LICENSE, images and
# lockfiles excepted).
status=0
for f in $(git ls-files | grep -v -e '^LICENSE$' -e '^deps/' -e '\.png$' -e '\.svg$' -e 'package-lock\.json$'); do
  [ -f "$f" ] || continue
  n=$(wc -l < "$f")
  if [ "$n" -gt 600 ]; then echo "$f: $n lines (at most 600)"; status=1; fi
done
exit $status
