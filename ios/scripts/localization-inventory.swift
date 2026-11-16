import Foundation
import SwiftSyntax
import SwiftParser

final class StringsVisitor: SyntaxVisitor {
    let file: String
    let source: String
    var rows: [[String: Any]] = []
    init(file: String, source: String) { self.file=file;self.source=source;super.init(viewMode: .sourceAccurate) }
    override func visit(_ node: StringLiteralExprSyntax) -> SyntaxVisitorContinueKind {
        var pieces: [String] = []
        var interpolations = 0
        var hasChinese = false
        for segment in node.segments {
            if let literal = segment.as(StringSegmentSyntax.self) {
                let s=literal.content.text
                if s.unicodeScalars.contains(where: { (0x3400...0x9fff).contains($0.value) }) { hasChinese=true }
                pieces.append(s)
            } else if segment.is(ExpressionSegmentSyntax.self) {
                interpolations += 1; pieces.append("%\(interpolations)$@")
            }
        }
        if hasChinese {
            let start=node.positionAfterSkippingLeadingTrivia.utf8Offset
            let end=node.endPositionBeforeTrailingTrivia.utf8Offset
            let prefix=source.utf8.prefix(start)
            var ancestors: [String]=[]
            var parent=node.parent
            for _ in 0..<5 { if let p=parent { ancestors.append(String(describing:p.kind));parent=p.parent } }
            rows.append(["file":file,"start":start,"end":end,"line":prefix.filter{$0==10}.count+1,
                         "literal":node.trimmedDescription,"key":pieces.joined(),"arguments":interpolations,"parents":ancestors])
        }
        return .visitChildren
    }
}
let root=URL(fileURLWithPath: CommandLine.arguments[1])
let paths=FileManager.default.enumerator(at: root, includingPropertiesForKeys:nil)!
var all: [[String:Any]]=[]
for case let file as URL in paths where file.pathExtension=="swift" {
 let source=try String(contentsOf:file,encoding:.utf8)
 let visitor=StringsVisitor(file:file.path,source:source);visitor.walk(Parser.parse(source:source));all+=visitor.rows
}
try JSONSerialization.data(withJSONObject:all,options:[.prettyPrinted,.sortedKeys]).write(to:URL(fileURLWithPath:CommandLine.arguments[2]))
