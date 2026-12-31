#!/bin/sh
# needs iverilog. The second run has a deliberately broken memory cell, which must be found.
set -e
iverilog -g2012 -DSIM -o /tmp/tb0 tb.v bringup.v && /tmp/tb0
iverilog -g2012 -DSIM -Ptb.FAULT=1 -o /tmp/tb1 tb.v bringup.v && /tmp/tb1
