package org.haotian.gnsscontrol;

public class WindowTest {
    public static void main(String[] args) {
        Window w = new Window(10000);
        for (int i=0; i<64; i++) w.status(10000+i*1000, 47, 0);
        assert w.statuses == 64 && !w.paired && w.fixes == 0;
        w.position(74000, 10000, false, true);
        w.position(74000, 75000, false, true);
        w.position(74000, 73000, true, true);
        w.position(74000, 73000, false, false);
        assert w.ignored == 4 && w.fixes == 0;
        w.position(74000, 73000, false, true);
        w.position(74000, 73000, false, true);
        assert w.fixes == 1 && w.firstFix == 63000 && !w.paired;
        w.status(79000, 8, 4);
        assert !w.paired;
        w.position(80000, 80000, false, true);
        assert w.paired && w.fixes == 2 && w.peakUsed == 4;
        assert w.active(189999) && !w.active(190000);
        Window another = new Window(500);
        another.position(501, 499, false, true);
        another.status(502, 1, 1);
        assert !another.paired;
        another.position(180500, 180500, false, true);
        assert another.fixes == 0;
        another = new Window(1000);
        another.position(2000, 2000, false, true);
        another.status(7000, 6, 3);
        assert another.paired;
        System.out.println("PASS stale, mock, duplicate, status-only, both orders, deadline");
    }
}
