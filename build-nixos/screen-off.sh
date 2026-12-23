#!/bin/sh
# Turn the panel and backlight off, and unbind fbcon so kernel/console
# output cannot wake the display again. Safe to run repeatedly.
for v in /sys/class/vtconsole/vtcon*; do
  case "$(cat "$v/name" 2>/dev/null)" in
    *"frame buffer"*) echo 0 > "$v/bind" 2>/dev/null || true ;;
  esac
done
for b in /sys/class/backlight/*/brightness; do
  [ -w "$b" ] && echo 0 > "$b" 2>/dev/null || true
done
for f in /sys/class/graphics/fb*/blank; do
  [ -w "$f" ] && echo 4 > "$f" 2>/dev/null || true
done
exit 0
