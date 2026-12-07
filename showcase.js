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
}

document.querySelector(".workspace").classList.add("enhanced");
selectFromHash();
window.addEventListener("hashchange", selectFromHash);
