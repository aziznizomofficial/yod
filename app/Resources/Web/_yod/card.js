"use strict";
(() => {
    const root = document.documentElement;
    const INTERACTIVE = "a, button, input, textarea, select, label, summary, video, audio, [onclick], [contenteditable], .tappable, canvas.interactive";

    function luminance([r, g, b]) {
        const f = (c) => ((c /= 255) <= 0.03928 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4);
        return 0.2126 * f(r) + 0.7152 * f(g) + 0.0722 * f(b);
    }
    const parse = (css) => (css.match(/[\d.]+/g) ?? []).map(Number);
    const opaque = (c) => c.length >= 3 && (c.length < 4 || c[3] > 0.5);

    /** Templates often hard-code black text or links. At night, give unreadable text the card's own colour. */
    function keepReadable(qa) {
        const page = parse(getComputedStyle(document.body).backgroundColor);
        const elements = [...qa.querySelectorAll("*")].slice(0, 800);
        for (const el of elements) {
            if (![...el.childNodes].some((n) => n.nodeType === 3 && n.data.trim())) continue;
            let back = page;
            for (let p = el; p && p !== document.body; p = p.parentElement) {
                const c = parse(getComputedStyle(p).backgroundColor);
                if (opaque(c)) { back = c; break; }
            }
            const text = parse(getComputedStyle(el).color);
            const [a, b] = [luminance(text), luminance(back)];
            if ((Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05) < 1.8) {
                el.style.setProperty("color", luminance(back) < 0.4 ? "#f2f2f7" : "#1c1c1e", "important");
                if (el.matches("a[href]")) el.style.textDecoration = "underline";
            }
        }
    }

    function shown(side, serial, animate) {
        const qa = document.getElementById("qa");
        if (root.classList.contains("nightMode")) keepReadable(qa);
        if (animate) {
            qa.classList.remove("enter");
            void qa.offsetWidth; // restart the animation
            qa.classList.add("enter");
        }
        let color = getComputedStyle(document.body).backgroundColor;
        if (!opaque(parse(color))) color = getComputedStyle(root).backgroundColor;
        yod("shown", { side, serial, background: parse(color) });
    }

    const calm = matchMedia("(prefers-reduced-motion: reduce)");
    const place = () => (scrollY > 0 ? null : document.getElementById("qa").getBoundingClientRect().top);

    /** A centred card makes room for its answer. Let the question glide there, and the answer fade in below it. */
    function glide(before) {
        const now = place();
        if (calm.matches || before === null || now === null) return;
        const qa = document.getElementById("qa");
        const line = document.getElementById("answer");
        if (Math.abs(before - now) > 1) {
            qa.animate([{ transform: `translateY(${before - now}px)` }, { transform: "none" }], { duration: 260, easing: "cubic-bezier(.2, .8, .2, 1)" });
        }
        for (let el = line; el; el = el.nextElementSibling) {
            const end = getComputedStyle(el).opacity;
            el.animate([{ opacity: 0 }, { opacity: end }], { duration: 220, easing: "ease-out" });
        }
    }

    function theme(night) {
        for (const name of ["nightMode", "night_mode", "night-mode"]) root.classList.toggle(name, night);
        root.dataset.bsTheme = night ? "dark" : "light";
    }

    window.yodCard = {
        setup({ night, centered, top, bottom }) {
            theme(night);
            document.body.classList.toggle("nightMode", night);
            document.body.classList.toggle("night_mode", night);
            root.classList.add("mobile");
            root.classList.toggle("centered", centered);
            root.style.setProperty("--yod-top", `${top}px`);
            root.style.setProperty("--yod-bottom", `${bottom}px`);
        },
        question(html, answer, bodyClass, serial) {
            _showQuestion(html, answer, bodyClass);
            _queueAction(() => shown("question", serial, true));
        },
        answer(html, bodyClass, serial) {
            const before = place();
            _showAnswer(html, bodyClass);
            _queueAction(() => {
                glide(before);
                shown("answer", serial, false);
            });
        },
        typed: () => getTypedAnswer(),
        blur: () => document.activeElement?.blur(),
        playing(side, index) {
            for (const el of document.querySelectorAll(".replay-button.playing")) el.classList.remove("playing");
            if (index < 0) return;
            for (const el of document.querySelectorAll(".replay-button")) {
                if (el.getAttribute("onclick")?.includes(`play:${side}:${index}'`)) el.classList.add("playing");
            }
        },
    };

    // A tap on empty space or plain text is a tap on the card. Links, buttons and selections keep theirs.
    document.addEventListener("click", (event) => {
        if (event.defaultPrevented || event.target.closest(INTERACTIVE)) return;
        if (String(getSelection())) return;
        yod("tap", { x: event.clientX / innerWidth, y: event.clientY / innerHeight });
    });
})();
