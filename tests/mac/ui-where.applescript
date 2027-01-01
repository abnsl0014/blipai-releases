-- Prints "X Y", the middle on the screen of the button in WINDOW whose name or description
-- contains LABEL, for a real click there (click.swift).
-- Usage: osascript tests/mac/ui-where.applescript Blip-AI "Start notes" "Blip AI Meeting"
on run argv
  set procName to item 1 of argv
  set label to item 2 of argv
  set windowName to item 3 of argv
  tell application "System Events" to tell process procName
    set w to window windowName
    -- Read once: a loop over (entire contents of w) itself reads the window again for every item.
    set els to entire contents of w
    repeat with e in els
      try
        if role of e is "AXButton" then
          -- One at a time: a button without a name gives "missing value", which isn't text.
          set n to ""
          try
            set n to name of e as text
          end try
          set d to ""
          try
            set d to description of e as text
          end try
          if n contains label or d contains label then
            set {x, y} to position of e
            set {ww, hh} to size of e
            return ((x + ww div 2) as text) & " " & ((y + hh div 2) as text)
          end if
        end if
      end try
    end repeat
  end tell
  error "no button \"" & label & "\" among " & (count of els) & " elements"
end run
