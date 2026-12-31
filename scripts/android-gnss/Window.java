package org.haotian.gnsscontrol;

final class Window {
    static final long LIMIT = 180000;
    final long start;
    long lastFix = -1, lastUsed = -1, firstFix = -1;
    int fixes, statuses, peakUsed, peakSignals, ignored;
    boolean paired;

    Window(long start) { this.start = start; }

    boolean active(long now) { return now >= start && now - start < LIMIT; }

    void status(long now, int signals, int used) {
        if (!active(now)) return;
        statuses++;
        peakUsed = Math.max(peakUsed, used);
        peakSignals = Math.max(peakSignals, signals);
        if (used > 0) lastUsed = now;
        pair();
    }

    void position(long now, long stamp, boolean mock, boolean gps) {
        if (!active(now)) return;
        if (mock || !gps || stamp < start || stamp > now || now-stamp > 5000 || stamp <= lastFix) {
            ignored++;
            return;
        }
        lastFix = stamp;
        if (fixes++ == 0) firstFix = stamp-start;
        pair();
    }

    private void pair() {
        if (lastFix >= 0 && lastUsed >= 0 && Math.abs(lastFix-lastUsed) <= 5000) paired = true;
    }
}
