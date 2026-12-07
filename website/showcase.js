const navigation = document.querySelector(".view-links");
const links = Array.from(navigation.querySelectorAll("a"));
const views = links.map(link => document.querySelector(link.hash));

function selectView(index) {
    links.forEach((link, position) => {
        const selected = position === index;
        if (selected) link.setAttribute("aria-current", "true");
        else link.removeAttribute("aria-current");
        views[position].hidden = !selected;
    });
}

navigation.addEventListener("click", event => {
    const index = links.indexOf(event.target.closest("a"));
    if (index < 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
    event.preventDefault();
    selectView(index);
    history.replaceState(null, "", links[index].hash);
});

function selectFromHash() {
    const index = links.findIndex(link => link.hash === location.hash);
    selectView(Math.max(0, index));
    if (index >= 0) navigation.scrollIntoView({block: "start"});
}

document.querySelector(".workspace").classList.add("enhanced");
selectFromHash();
window.addEventListener("hashchange", selectFromHash);

const demo = document.querySelector(".query-workbench");
const source = demo.querySelector(".query-source");
const typing = demo.querySelector(".query-typing");
const typedText = typing.querySelector("code");
const replay = demo.querySelector(".query-replay");
const motion = matchMedia("(prefers-reduced-motion: no-preference)");
let typingFrame;

function finishQuery() {
    cancelAnimationFrame(typingFrame);
    typing.hidden = true;
    demo.classList.remove("is-typing");
}

function animateQuery() {
    finishQuery();
    if (!motion.matches) return;

    const sql = source.textContent;
    const cursorDelay = 420;
    const typingDuration = 2450;
    const executionDelay = 320;
    let started;
    typedText.textContent = "";
    typing.hidden = false;
    demo.classList.add("is-typing");

    function step(now) {
        started ??= now;
        const elapsed = now - started;
        const progress = Math.max(0, Math.min(1, (elapsed - cursorDelay) / typingDuration));
        typedText.textContent = sql.slice(0, Math.floor(progress * sql.length));
        if (elapsed >= cursorDelay + typingDuration + executionDelay) {
            finishQuery();
        } else {
            typingFrame = requestAnimationFrame(step);
        }
    }

    typingFrame = requestAnimationFrame(step);
}

replay.hidden = !motion.matches;
replay.addEventListener("click", animateQuery);
motion.addEventListener("change", () => {
    finishQuery();
    replay.hidden = !motion.matches;
});

if (motion.matches && "IntersectionObserver" in window) {
    const observer = new IntersectionObserver(entries => {
        if (!entries.some(entry => entry.isIntersecting)) return;
        observer.disconnect();
        animateQuery();
    }, { threshold: 0.55 });
    observer.observe(demo);
}

const diagram = document.querySelector(".diagram-example");
const trace = diagram.querySelector("#relation-trace");
const traceVisibility = diagram.querySelector("#relation-visibility");
const replayTrace = diagram.querySelector(".diagram-replay");

if (typeof trace.beginElement === "function") {
    function playTrace() {
        if (!motion.matches) return;
        trace.beginElement();
        traceVisibility.beginElement();
    }

    replayTrace.hidden = !motion.matches;
    replayTrace.addEventListener("click", playTrace);
    motion.addEventListener("change", () => {
        replayTrace.hidden = !motion.matches;
        if (!motion.matches) {
            trace.endElement();
            traceVisibility.endElement();
        }
    });
    if (motion.matches && "IntersectionObserver" in window) {
        const observer = new IntersectionObserver(entries => {
            if (!entries.some(entry => entry.isIntersecting)) return;
            observer.disconnect();
            playTrace();
        }, { threshold: 0.65 });
        observer.observe(diagram);
    }
}
