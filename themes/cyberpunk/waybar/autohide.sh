#!/bin/bash

BAR_HEIGHT=45   # adjust if your bar is taller
WAYBAR_RULE_HIDE="opacity 0, waybar"
WAYBAR_RULE_SHOW="opacity 1, waybar"

# Set initial hide rule
hyprctl keyword layerrule "$WAYBAR_RULE_HIDE"

while true; do
    # Get mouse Y coordinate
    Y=$(hyprctl cursorpos | awk -F',' '{print $2}' | tr -d ' ')

    # If cursor is within bar height → show
    if [ "$Y" -le "$BAR_HEIGHT" ]; then
        hyprctl keyword layerrule "$WAYBAR_RULE_SHOW" > /dev/null 2>&1
    else
        hyprctl keyword layerrule "$WAYBAR_RULE_HIDE" > /dev/null 2>&1
    fi

    sleep 0.08
done
