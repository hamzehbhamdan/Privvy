// The `finances` command-line tool. For now a stand-in that only says it isn't built yet; the real tool replaces it.
import Foundation

@main
enum FinancesCLI {
    static func main() {
        FileHandle.standardError.write(Data("finances: not built yet\n".utf8))
        exit(1)
    }
}
