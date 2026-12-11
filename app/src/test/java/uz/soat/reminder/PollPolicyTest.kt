package uz.soat.reminder

import org.junit.Assert.assertEquals
import org.junit.Test

class PollPolicyTest {

    @Test
    fun `muvaffaqiyatli pollda 5 soniya`() {
        assertEquals(5_000L, PollPolicy.nextDelayMs(0, unauthorized = false))
    }

    @Test
    fun `ketma-ket xatolarda kutish uzayadi va 30 soniyada to'xtaydi`() {
        val delays = (1..6).map { PollPolicy.nextDelayMs(it, unauthorized = false) }
        assertEquals(listOf(10_000L, 20_000L, 30_000L, 30_000L, 30_000L, 30_000L), delays)
    }

    @Test
    fun `401 da bir daqiqa kutiladi`() {
        assertEquals(60_000L, PollPolicy.nextDelayMs(0, unauthorized = true))
        assertEquals(60_000L, PollPolicy.nextDelayMs(5, unauthorized = true))
    }

    @Test
    fun `aloqa muammosi uchinchi ketma-ket xatodan boshlab ko'rsatiladi`() {
        assertEquals(listOf(3, 4, 5, 6), (0..6).filter { PollPolicy.connectionProblem(it) })
    }

    @Test
    fun `tebranish darhol va keyin besh daqiqada bir`() {
        assertEquals(true, PollPolicy.shouldBuzzProblem(null))
        assertEquals(false, PollPolicy.shouldBuzzProblem(30_000L))
        assertEquals(false, PollPolicy.shouldBuzzProblem(PollPolicy.PROBLEM_REBUZZ_MS - 1))
        assertEquals(true, PollPolicy.shouldBuzzProblem(PollPolicy.PROBLEM_REBUZZ_MS))
    }

    @Test
    fun `muammo bitta emas ikki ketma-ket muvaffaqiyatdan keyin yopiladi`() {
        assertEquals(false, PollPolicy.shouldClearProblem(0))
        assertEquals(false, PollPolicy.shouldClearProblem(1))
        assertEquals(true, PollPolicy.shouldClearProblem(2))
    }

    @Test
    fun `qabul qilingan chaqiruvlar bildirishnomasi olib tashlanadi`() {
        assertEquals(setOf(2, 3), PollPolicy.closedCalls(setOf(1, 2, 3), setOf(1, 4)))
        assertEquals(emptySet<Int>(), PollPolicy.closedCalls(emptySet(), setOf(1)))
    }
}
