// Keep the custom domain in sync with the release script's GitHub Pages deploy.
export default {
  async fetch(request) {
    const { pathname, protocol } = new URL(request.url)
    if (protocol !== "https:") return Response.redirect("https://glide.krose.work" + pathname, 301)
    if (!["GET", "HEAD"].includes(request.method)) return new Response(null, {status: 405})
    if (!/^\/[\w.-]*$/.test(pathname)) return new Response("Not found", {status: 404})
    const headers = new Headers()
    for (const key of ["Range", "If-None-Match", "If-Modified-Since"]) {
      if (request.headers.has(key)) headers.set(key, request.headers.get(key))
    }
    const response = await fetch("https://killa-kyle.github.io/glide-mac" + pathname, {
      method: request.method, headers, redirect: "manual"
    })
    const result = new Response(response.body, response)
    if (["/", "/index.html", "/appcast.xml"].includes(pathname)) {
      result.headers.set("Cache-Control", "no-cache")
    }
    return result
  }
}
