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
const traceToggle = diagram.querySelector(".diagram-replay");
let tracePaused = false;
let traceVisible = false;

function updateTrace() {
    diagram.classList.toggle("is-tracing", motion.matches && traceVisible && !tracePaused && !document.hidden);
    traceToggle.hidden = !motion.matches;
    traceToggle.textContent = tracePaused ? "Play animation" : "Pause animation";
}

if ("IntersectionObserver" in window) {
    const diagramObserver = new IntersectionObserver(([entry]) => {
        traceVisible = entry.isIntersecting;
        updateTrace();
    }, { threshold: 0.35 });
    diagramObserver.observe(diagram);

    const sequenceObserver = new IntersectionObserver((entries, observer) => {
        for (const entry of entries) {
            if (!entry.isIntersecting) continue;
            entry.target.classList.add("show-sequence");
            observer.unobserve(entry.target);
        }
    }, { threshold: 0.65 });
    for (const example of document.querySelectorAll(".sequence-example")) sequenceObserver.observe(example);

    traceToggle.addEventListener("click", () => {
        tracePaused = !tracePaused;
        updateTrace();
    });
    motion.addEventListener("change", updateTrace);
    document.addEventListener("visibilitychange", updateTrace);
    updateTrace();
}


const mcpFlow = document.querySelector(".mcp-flow");
const mcpReplay = mcpFlow.querySelector(".mcp-replay");
const mcpPackets = mcpFlow.querySelectorAll(".mcp-packet");

function playMCPFlow() {
    if (!motion.matches) return;

    mcpPackets.forEach((packet, index) => {
        packet.getAnimations().forEach(animation => animation.cancel());
        packet.animate([
            { transform: "translateX(0)", opacity: 0 },
            { transform: "translateX(10%)", opacity: 1, offset: 0.1 },
            { transform: "translateX(90%)", opacity: 1, offset: 0.9 },
            { transform: "translateX(100%)", opacity: 0 },
        ], { duration: 550, delay: index * 550 });
        packet.animate([
            { transform: "translateX(100%)", opacity: 0 },
            { transform: "translateX(90%)", opacity: 1, offset: 0.1 },
            { transform: "translateX(10%)", opacity: 1, offset: 0.9 },
            { transform: "translateX(0)", opacity: 0 },
        ], { duration: 550, delay: 1320 + (mcpPackets.length - 1 - index) * 550 });
    });
}

function updateMCPMotion() {
    mcpReplay.hidden = !motion.matches;
    if (!motion.matches) mcpPackets.forEach(packet => packet.getAnimations().forEach(animation => animation.cancel()));
}

updateMCPMotion();
mcpReplay.addEventListener("click", playMCPFlow);
motion.addEventListener("change", updateMCPMotion);

if ("IntersectionObserver" in window) {
    const mcpObserver = new IntersectionObserver(([entry]) => {
        if (!entry.isIntersecting) return;
        mcpObserver.disconnect();
        playMCPFlow();
    }, { threshold: 0.65 });
    mcpObserver.observe(mcpFlow);
}
