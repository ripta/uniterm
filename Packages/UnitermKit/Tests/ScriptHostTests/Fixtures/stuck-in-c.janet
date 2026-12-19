(import uniterm)

# Waits a moment, then reads two bytes from standard input in one call. The test writes one and
# never the second. Once the first is gone from the pipe, the helper is inside the read, waiting
# for the second. The read is one C call that Janet's interrupt flag never reaches, so only a kill
# ends it.
#
# The wait comes first on purpose. A main thread blocked in it looks just like one blocked in the
# read, so a test that waits for a blocked thread instead of the taken byte interrupts too early.
(os/sleep 0.2)

(file/read stdin 2)
