package tw.smarthelmet.smart_helmet_hud

// 所有操作與回呼都回到主執行緒，逾時或停止後，舊回呼不能推進新的解析工作。
internal class SerialResolver<T>(
    private val schedule: (Runnable) -> Unit,
    private val unschedule: (Runnable) -> Unit,
    private val resolve: (T, (T?) -> Unit) -> (() -> Unit),
    private val deliver: (T) -> Unit,
) {
    private val queue = ArrayDeque<T>()
    private var timeout: Runnable? = null
    private var cancel: (() -> Unit)? = null

    fun enqueue(item: T) {
        if (queue.size >= 32) return
        queue.addLast(item)
        drain()
    }

    fun clear() {
        queue.clear()
        timeout?.let(unschedule)
        timeout = null
        val previous = cancel
        cancel = null
        previous?.invoke()
    }

    private fun drain() {
        while (timeout == null && queue.isNotEmpty()) {
            val item = queue.removeFirst()
            lateinit var deadline: Runnable
            fun finish(result: T?, expired: Boolean) {
                if (timeout !== deadline) return
                unschedule(deadline)
                timeout = null
                val previous = cancel
                cancel = null
                if (expired) previous?.invoke()
                try {
                    if (result != null) deliver(result)
                } finally {
                    drain()
                }
            }
            deadline = Runnable { finish(null, true) }
            timeout = deadline
            schedule(deadline)
            try {
                val stop = resolve(item) { finish(it, false) }
                if (timeout === deadline) cancel = stop
            } catch (_: Exception) {
                if (timeout !== deadline) return
                unschedule(deadline)
                timeout = null
            }
        }
    }
}
