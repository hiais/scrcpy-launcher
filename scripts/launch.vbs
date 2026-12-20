Option Explicit
Dim fso, sh, root, ps, chooser, cmd, i, a
Set fso = CreateObject("Scripting.FileSystemObject")
Set sh = CreateObject("WScript.Shell")
root = fso.GetParentFolderName(fso.GetParentFolderName(WScript.ScriptFullName))
ps = sh.ExpandEnvironmentStrings("%SystemRoot%") & "\System32\WindowsPowerShell\v1.0\powershell.exe"
chooser = root & "\src\launch-entry.ps1"
If Not fso.FileExists(chooser) Then
    WScript.Quit 1
End If
cmd = """" & ps & """ -NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File """ & chooser & """"
For i = 0 To WScript.Arguments.Count - 1
    a = WScript.Arguments(i)
    If InStr(a, " ") > 0 Then
        cmd = cmd & " """ & a & """"
    Else
        cmd = cmd & " " & a
    End If
Next
sh.Run cmd, 0, False
