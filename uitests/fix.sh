#!/bin/zsh
# raw screenshots are portrait-pixel; names end @L.raw.png / @R.raw.png (landscape) or .raw.png (portrait)
cd /private/tmp/claude-501/s/985691469281/scratchpad/uitest-out
for f in *.raw.png(N); do
  n=${f%.raw.png}
  if [[ $n == *@L ]]; then cp $f ${n%@L}.png; sips -r 270 ${n%@L}.png >/dev/null
  elif [[ $n == *@R ]]; then cp $f ${n%@R}.png; sips -r 90 ${n%@R}.png >/dev/null
  else cp $f $n.png; fi
done
