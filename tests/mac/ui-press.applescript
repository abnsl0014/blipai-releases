-- (A button that stays pressed, like a language in the language picker, is an AXCheckBox.)
-- Presses the first button whose name or description contains LABEL, in any window of
-- an Electron app (Chromium's accessibility tree is turned on first), like a click.
-- With no such button, a text that is exactly LABEL: the dashboard's sidebar items (the
-- Meetings tab) are divs with an onclick, so the text or the item around it takes the press.
-- With WINDOW, only in the window of that name (quicker: a big window takes seconds).
-- Usage: osascript tests/mac/ui-press.applescript Blip-AI "Retry" ["Blip AI"]
on run argv
	set procName to item 1 of argv
	set label to item 2 of argv
	set onlyWindow to ""
	if (count of argv) > 2 then set onlyWindow to item 3 of argv
	set seen to ""
	with timeout of 60 seconds
		tell application "System Events"
			tell process procName
				try
					set value of attribute "AXManualAccessibility" to true
				end try
				delay 1
				repeat with w in windows
					set wName to ""
					try
						set wName to name of w as text
					end try
					set seen to seen & "\"" & wName & "\" "
					if onlyWindow is "" or wName is onlyWindow then
						try
							set els to entire contents of w
							repeat with e in els
								try
									if role of e is "AXButton" or role of e is "AXCheckBox" then
										set n to ""
										try
											set n to name of e as text
										end try
										set d to ""
										try
											set d to description of e as text
										end try
										if n contains label or d contains label then
											perform action "AXPress" of e
											return "pressed \"" & n & "\" in " & wName
										end if
									end if
								end try
							end repeat
						end try
					end if
				end repeat
				repeat with w in windows
					set wName to ""
					try
						set wName to name of w as text
					end try
					if onlyWindow is "" or wName is onlyWindow then
						try
							set els to entire contents of w
							repeat with e in els
								try
									if role of e is "AXStaticText" then
										set v to ""
										try
											set v to value of e as text
										end try
										if v is "" then
											try
												set v to name of e as text
											end try
										end if
										if v is label then
											try
												perform action "AXPress" of e
												return "pressed text \"" & v & "\" in " & wName
											end try
											try
												perform action "AXPress" of (value of attribute "AXParent" of e)
												return "pressed the item around text \"" & v & "\" in " & wName
											end try
										end if
									end if
								end try
							end repeat
						end try
					end if
				end repeat
			end tell
		end tell
	end timeout
	error "no button or text \"" & label & "\" in windows " & seen
end run
