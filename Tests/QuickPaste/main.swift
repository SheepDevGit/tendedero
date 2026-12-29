import Foundation

var checks = 0
func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    if !condition() {
        fputs("FAIL: \(message)\n", stderr)
        exit(1)
    }
}

let a = UUID(), b = UUID(), c = UUID()
var t = QuickPasteTracker()

expect(t.pasted(changeCount: 1, at: 1, window: 30) == nil, "Nothing copied, nothing removed")

t.began(changeCount: 1, at: 100)
expect(!t.captured(a, changeCount: 1), "First copy is recorded")
expect(t.pasted(changeCount: 1, at: 129.9, window: 30) == [a], "Paste just before 30 seconds removes the copy")
expect(t.pasted(changeCount: 1, at: 129.95, window: 30) == nil, "Repeated paste removes only once")

t.began(changeCount: 2, at: 200)
_ = t.captured(a, changeCount: 2)
expect(t.pasted(changeCount: 2, at: 230, window: 30) == nil, "Paste at 30 seconds keeps the item")
expect(t.pasted(changeCount: 2, at: 201, window: 30) == nil, "An expired copy stays expired")

t.began(changeCount: 3, at: 300)
_ = t.captured(a, changeCount: 3)
t.began(changeCount: 4, at: 301)
_ = t.captured(b, changeCount: 4)
_ = t.captured(a, changeCount: 3)
expect(t.pasted(changeCount: 4, at: 302, window: 30) == [b], "Only the latest copy is eligible, including late arrivals")

t.began(changeCount: 5, at: 400)
_ = t.captured(a, changeCount: 5)
expect(t.pasted(changeCount: 6, at: 401, window: 30) == nil, "Changed clipboard prevents removal")
expect(t.current == nil, "Changed clipboard invalidates the copy")

t.began(changeCount: 7, at: 500)
t.setLoading(changeCount: 7, true)
expect(t.pasted(changeCount: 7, at: 501, window: 30) == [], "Paste while a file is loading is remembered")
expect(t.pasted(changeCount: 7, at: 502, window: 30) == nil, "Second paste while loading does nothing")
expect(t.captured(b, changeCount: 7), "Loaded file inherits the earlier paste")
expect(t.captured(c, changeCount: 7), "Every file of one copy is included")
t.loaded(changeCount: 7)
expect(t.current == nil, "Loaded and pasted copy is finished")

t.began(changeCount: 8, at: 600)
t.setLoading(changeCount: 8, true)
t.began(changeCount: 9, at: 601)
_ = t.captured(c, changeCount: 9)
t.loaded(changeCount: 8)
expect(!t.captured(a, changeCount: 8), "Old asynchronous file does not replace the latest copy")
expect(t.pasted(changeCount: 9, at: 611, window: 10) == nil, "Configured window is respected")

t.began(changeCount: 10, at: 700)
_ = t.captured(a, changeCount: 10)
t.invalidate()
expect(t.pasted(changeCount: 10, at: 701, window: 30) == nil, "Invalidated copy is kept")

print("Quick paste checks passed: \(checks)")
