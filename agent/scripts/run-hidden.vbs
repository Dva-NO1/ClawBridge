' Zero-console-window background launcher for ClawBridgeAgentHost Scheduled Task
Set fso = CreateObject("Scripting.FileSystemObject")
Set shell = CreateObject("WScript.Shell")

scriptDir = fso.GetParentFolderName(WScript.ScriptFullName)
agentBridgeDir = fso.GetParentFolderName(scriptDir)
entryMjs = fso.BuildPath(agentBridgeDir, "host\index.mjs")

nodeExe = "node.exe"
If WScript.Arguments.Count >= 1 Then
  nodeExe = WScript.Arguments(0)
End If

If WScript.Arguments.Count >= 2 Then
  If Len(WScript.Arguments(1)) > 0 Then
    Set procEnv = shell.Environment("PROCESS")
    procEnv("CLAWBRIDGE_AGENT_DATA_DIR") = WScript.Arguments(1)
  End If
End If

shell.CurrentDirectory = agentBridgeDir
cmd = """" & nodeExe & """ """ & entryMjs & """"
shell.Run cmd, 0, True
