package tw.smarthelmet.smart_helmet_hud

// 以手動計時器驗證佇列，不需要連線手機或真的等待逾時。
fun main() {
    val timers = mutableSetOf<Runnable>()
    val replies = mutableMapOf<Int, (Int?) -> Unit>()
    val delivered = mutableListOf<Int>()
    val cancelled = mutableListOf<Int>()
    val resolver = SerialResolver<Int>(
        schedule = { timers.add(it) },
        unschedule = { timers.remove(it) },
        resolve = { item, done ->
            if (item == 2) error("模擬同步失敗")
            replies[item] = done
            val stop: () -> Unit = { cancelled.add(item) }
            stop
        },
        deliver = { delivered.add(it) },
    )
    resolver.enqueue(1)
    resolver.enqueue(2)
    resolver.enqueue(3)
    check(replies.keys == setOf(1))
    val deadline = timers.single()
    deadline.run()
    check(cancelled == listOf(1) && replies.containsKey(3))
    replies.getValue(1)(1)
    deadline.run()
    check(delivered.isEmpty() && timers.size == 1)
    replies.getValue(3)(3)
    check(delivered == listOf(3) && timers.isEmpty())
    resolver.enqueue(4)
    resolver.enqueue(5)
    resolver.clear()
    resolver.enqueue(6)
    replies.getValue(4)(4)
    check(cancelled == listOf(1, 4) && !replies.containsKey(5))
    replies.getValue(6)(null)
    check(timers.isEmpty() && delivered == listOf(3))
    for (id in 7..50) resolver.enqueue(id)
    for (id in 7..39) replies.getValue(id)(id)
    check(timers.isEmpty() && !replies.containsKey(40))
    println("NSD 逾時、同步例外、遲到回呼、清除、容量與失敗恢復通過")
}
