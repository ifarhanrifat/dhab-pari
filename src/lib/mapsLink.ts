// A plain Google Maps *search* URL, not an embedded map -- no API key, no
// billing, works from any public web page. Same technique the Directory
// page's own local copy of this already used; pulled out here so the
// Agriculture Hub's help-center cards can share it instead of a third
// copy-pasted version.
export function mapsSearchUrl(name: string, location: string) {
  return `https://www.google.com/maps/search/?api=1&query=${encodeURIComponent(`${name} ${location}`)}`
}
