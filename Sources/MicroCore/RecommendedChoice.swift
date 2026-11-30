import Foundation

public enum RecommendedChoice {
    public static func marked(_ label:String) -> Bool {
        label.range(of:#"[\(\[（]\s*(?:recommended|추천|권장)\s*[\)\]）]"#,options:[.regularExpression,.caseInsensitive]) != nil
    }

    /// A live numbered picker has contiguous option numbers, one selection cursor,
    /// and a navigation footer. Ignore past questions elsewhere in the viewport.
    public static func movement(in screen:String) -> Int? {
        let lines=screen.components(separatedBy:.newlines)
        guard let footer=lines.lastIndex(where:{ !$0.trimmingCharacters(in:.whitespaces).isEmpty }),
              lines[footer].range(of:#"(?i)(enter|return|엔터)"#,options:.regularExpression) != nil,
              lines[footer].range(of:#"(?i)(esc|tab|↑|↓|navigate|취소)"#,options:.regularExpression) != nil else { return nil }
        let pattern = #/^\s*([›❯>→]?)\s*(\d+)[.)]\s+(.+)$/#
        var choices=[(number:Int, cursor:Bool, recommended:Bool)]()
        for line in lines[..<footer].reversed(){
            guard let match=line.wholeMatch(of:pattern), let number=Int(match.2) else { continue }
            choices.append((number,!match.1.isEmpty,marked(String(match.3))))
            if number==1 { break }
        }
        choices.reverse()
        guard choices.count>=2,choices.map(\.number)==Array(1...choices.count) else {return nil}
        let cursors=choices.filter(\.cursor), targets=choices.filter(\.recommended)
        guard cursors.count==1,targets.count==1 else {return nil}
        return targets[0].number-cursors[0].number
    }
}
