// Moves something to exactly the given name, in one step.
//   new      only if nothing has the name, not even an empty folder
//   swap     exchanges it with what has the name now
//   replace  replaces a file that has the name, but never a folder
import Foundation

let arguments = CommandLine.arguments
let flags = ["new": RENAME_EXCL, "swap": RENAME_SWAP, "replace": 0]
guard arguments.count == 4, let flag = flags[arguments[1]] else { exit(2) }
if renamex_np(arguments[2], arguments[3], UInt32(flag)) != 0 {
    fputs("“\(arguments[3])”: \(String(cString: strerror(errno)))\n", stderr)
    exit(1)
}
