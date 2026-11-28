import Darwin
import ScriptRuntime

LoaderScrub.enforce()

exit(ScriptHelperMain.run(arguments: CommandLine.arguments, identity: .unchecked))
