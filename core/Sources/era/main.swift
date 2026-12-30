import EraService
import Foundation

exit(await CLI(dependencies: .live).run(Array(CommandLine.arguments.dropFirst())))
