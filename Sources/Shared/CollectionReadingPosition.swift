// Keep a visible text position across width changes caused by moving the same web view.
// The range stays in WebKit's isolated script world and is discarded with the document.
let collectionReadingPositionScript = #"""
(() => {
    let width = innerWidth;
    let position;
    let restored;

    function contentRange(scroller) {
        const root = scroller === document.scrollingElement;
        const bounds = root ? {top: 0, left: 0, right: innerWidth, bottom: innerHeight}
                            : scroller.getBoundingClientRect();
        const left = Math.max(0, bounds.left);
        const right = Math.min(innerWidth, bounds.right);
        const top = Math.max(0, bounds.top);
        const bottom = Math.min(innerHeight, bounds.bottom);
        for (const y of [top + 16, top + 42, top + 74, top + 110]) {
            if (y >= bottom) break;
            for (const x of [(left + right) / 2, left + (right - left) * 0.25]) {
                const range = document.caretRangeFromPoint(x, y);
                const text = range?.startContainer;
                if (text?.nodeType !== Node.TEXT_NODE || !text.data.trim() || !scroller.contains(text)) continue;
                let overlay = false;
                for (let element = text.parentElement; element && element !== scroller; element = element.parentElement) {
                    const mode = getComputedStyle(element).position;
                    if (mode === "fixed" || mode === "sticky") { overlay = true; break; }
                }
                const rect = range.getBoundingClientRect();
                if (!overlay && rect.height > 0 && rect.bottom > top && rect.top < bottom) {
                    return {range, text, offset: rect.top - bounds.top};
                }
            }
        }
    }

    document.addEventListener("scroll", event => {
        if (innerWidth !== width || innerHeight < 2) return;
        const scroller = event.target === document ? document.scrollingElement : event.target;
        if (!(scroller instanceof Element) || scroller.scrollHeight <= scroller.clientHeight) return;
        const top = scroller.scrollTop;
        if (restored?.scroller === scroller && Math.abs(restored.top - top) < 1) return;
        restored = undefined;
        position = {scroller, progress: top / (scroller.scrollHeight - scroller.clientHeight),
                    anchor: top > 0 ? contentRange(scroller) : undefined};
    }, {capture: true, passive: true});

    function restore(saved) {
        if (!saved?.scroller.isConnected) return;
        const {scroller, progress, anchor} = saved;
        let top = progress * Math.max(0, scroller.scrollHeight - scroller.clientHeight);
        if (anchor?.text.isConnected && anchor.range.startContainer === anchor.text) {
            const rect = anchor.range.getBoundingClientRect();
            const origin = scroller === document.scrollingElement ? 0 : scroller.getBoundingClientRect().top;
            if (rect.height > 0) top = scroller.scrollTop + rect.top - origin - anchor.offset;
        }
        scroller.scrollTo({top, behavior: "instant"});
        restored = {scroller, top: scroller.scrollTop};
    }

    // iOS can restore the previous presentation's scroll offset on dismissal. Hold an
    // independent anchor until the new host is visible and its viewport has settled.
    let transfer;
    globalThis.suishouCaptureReadingPosition = () => {
        const scroller = position?.scroller.isConnected ? position.scroller : document.scrollingElement;
        if (!scroller) return;
        const range = Math.max(1, scroller.scrollHeight - scroller.clientHeight);
        transfer = {scroller, progress: scroller.scrollTop / range,
                    anchor: scroller.scrollTop > 0 ? contentRange(scroller) : undefined};
    };
    globalThis.suishouRestoreReadingPosition = () => {
        if (transfer) {
            restore(transfer);
            position = transfer;
        }
    };

    addEventListener("resize", () => {
        if (innerWidth < 2 || innerHeight < 2 || innerWidth === width) return;
        width = innerWidth;
        restore(position);
    });
})();
"""#
