package uz.soat.reminder

import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * The room number is the one piece of text a nurse reads at a glance, and it is
 * not the tidy "101" the UI was written for: the clinics running this today have
 * rooms named "306- xona" and "314-xona " -- trailing space included. Both rules
 * below were written against what the Wear emulator actually drew, not against a
 * guess: the chip said "Xona 314-xona", and a nine-character number at 48sp pushed
 * the acknowledge button off a 384x384 screen.
 */
class RoomLabelTest {

    @Test
    fun `a plain number gets the Xona prefix`() {
        assertEquals("Xona 101", roomChipLabel("101"))
        assertEquals("Xona 7", roomChipLabel("7"))
    }

    @Test
    fun `a number that already says xona is not repeated`() {
        assertEquals("314-xona", roomChipLabel("314-xona"))
        assertEquals("306- xona", roomChipLabel("306- xona"))
        assertEquals("212-XONA", roomChipLabel("212-XONA"))
    }

    @Test
    fun `surrounding whitespace never reaches the screen`() {
        assertEquals("314-xona", roomChipLabel("  314-xona  "))
        assertEquals("Xona 101", roomChipLabel(" 101 "))
    }

    @Test
    fun `the font size steps down as the number gets longer`() {
        val short = roomNumberFontSize("101").value
        val medium = roomNumberFontSize("306-12").value
        val long = roomNumberFontSize("306- xona").value
        val absurd = roomNumberFontSize("306- xona ikkinchi").value

        assertEquals(true, short > medium)
        assertEquals(true, medium > long)
        assertEquals(true, long > absurd)
    }

    @Test
    fun `a real nine character room number stays off the largest size`() {
        // 48sp wrapped "306- xona" onto three lines and hid the acknowledge button.
        assertEquals(26f, roomNumberFontSize("306- xona").value)
        assertEquals(26f, roomNumberFontSize("314-xona ").value)
    }
}
