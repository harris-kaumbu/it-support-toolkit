<#
    Step 1 of Get-EnrollmentHealth.ps1, on its own for learning.

    Runs `dsregcmd /status` and turns its "Name : Value" lines into a hashtable,
    so later steps can ask things like $dsreg['AzureAdJoined'].

    Run it:  .\learn\step1-dsregcmd.ps1
#>

# An empty hashtable to hold Name -> Value pairs.
$dsreg = @{}

# Run dsregcmd. PowerShell gives back one string per output line.
# 2>$null hides anything dsregcmd writes to its error stream.
$raw = & dsregcmd.exe /status 2>$null

# The lines we want look like this (names are right-aligned with spaces):
#              AzureAdJoined : NO
#                 TenantName : Contoso
#   MdmUrl : https://enrollment.manage.microsoft.com/...   <- value contains colons
#
# The regex, piece by piece:
#   ^                  start of the line
#   \s*                any spaces before the name (the padding)
#   ([A-Za-z0-9 ]+?)   GROUP 1 = the name: letters, digits, spaces.
#                      No colon allowed, so it stops at the FIRST colon.
#                      +? is lazy: as few characters as possible, so the
#                      spaces before the colon are left for the next \s*
#   \s*                spaces between the name and the colon
#   :                  the colon itself
#   \s*                spaces after the colon
#   (.*)               GROUP 2 = the value: the rest of the line, colons and all
#   $                  end of the line
#
# Lines that don't match (blank lines, +----+ borders, | Device State | headings)
# are skipped by the if.
foreach ($line in $raw) {
    if ($line -match '^\s*([A-Za-z0-9 ]+?)\s*:\s*(.*)$') {
        # -match fills $Matches: [0] = whole line, [1] = name, [2] = value.
        # Trim() removes leftover spaces; if a name repeats, the last value wins.
        $dsreg[$Matches[1].Trim()] = $Matches[2].Trim()
    }
}

# Show what we got.
"dsregcmd printed $($raw.Count) lines; $($dsreg.Count) became hashtable entries."
''
$dsreg.GetEnumerator() | Sort-Object Name | Format-Table Name, Value -AutoSize

# Try it yourself after running:  $dsreg['AzureAdJoined']   (keys ignore case)
