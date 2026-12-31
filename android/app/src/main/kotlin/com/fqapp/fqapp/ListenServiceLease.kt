package com.fqapp.fqapp

/** Main-thread lifecycle identity, independent of cancellable startup receipts. */
internal class ListenServiceLease {
    data class Token(val serial: Long, val owner: String, val revision: Long)
    private var serial = 0L
    var current: Token? = null
        private set

    fun request(owner: String, revision: Long): Token =
        Token(++serial, owner, revision).also { current = it }

    fun retire(token: Token): Boolean {
        if (current != token) return false
        current = null
        return true
    }

    fun isRetired(token: Token): Boolean = current == null && serial == token.serial

    fun clear(owner: String? = null): Boolean {
        if (owner != null && current != null && current?.owner != owner) return false
        current = null
        ++serial
        return true
    }
}
