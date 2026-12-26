#if DEBUG
import Foundation
import TwilDiaryCore

/// Cines for the screen tests (`--ui-cines`): the same few clips each time, and a page of our own in
/// YouTube's place, which plays a moving picture and answers as YouTube's player does. No network.
/// `--ui-cines-live`: YouTube's own player instead, with the Blender films. Never in a release.
enum CinesSample {
    private static let arguments = ProcessInfo.processInfo.arguments
    static let live = arguments.contains("--ui-cines-live")
    static let on = live || arguments.contains("--ui-cines")
    /// `--ui-trailer`: every title page has a trailer, on the pretend player.
    static let trailer = arguments.contains("--ui-trailer")
    /// How long the first clips take to come.
    static let wait: Double = arguments.contains("--ui-cines-slow") ? 6 : 0.2

    static func forget() { for key in ["cines.stills", "cines.next", "cines.sound", "cines.zoomed"] { UserDefaults.standard.removeObject(forKey: key) } }

    private struct Entry { let id: String; let live: String; let name: String; let tmdb: Int; let movie: Bool; let year: Int; let art: String; let genres: [String]; let why: String?; let rating: Double?; let short: Bool; let kind: String; let overview: String }
    private static let entries: [Entry] = [
        Entry(id: "sample-0001", live: "aqz-KE-bpKQ", name: "Frieren: Beyond Journey’s End", tmdb: 910101, movie: false, year: 2023, art: "asset:frieren-backdrop-1313477", genres: ["Adventure", "Fantasy"],
              why: "Because you loved Severance", rating: 8.8, short: false, kind: "Official trailer",
              overview: "After the party of heroes defeated the Demon King, they went their own ways. The elf mage Frieren, who lives far longer than her friends, sets out again to learn what the years with them meant. Along the way she takes on a young apprentice, meets old companions, and finds that the smallest moments are the ones she remembers best."),
        Entry(id: "sample-0002", live: "eRsGyueVLvQ", name: "Severance", tmdb: 910102, movie: false, year: 2022, art: "asset:severance-backdrop", genres: ["Drama", "Mystery"],
              why: "On your Planned list", rating: 8.4, short: false, kind: "Official teaser",
              overview: "Mark leads a team of office workers whose memories have been surgically divided between their work and personal lives."),
        Entry(id: "sample-0003", live: "R6MlUcmOul8", name: "Call of the Night", tmdb: 910103, movie: false, year: 2022, art: "asset:night-backdrop", genres: ["Comedy", "Romance"],
              why: "Because you like comedy", rating: 8.1, short: true, kind: "Short", overview: "A boy who can’t sleep walks the town at night and meets a vampire."),
        Entry(id: "sample-0004", live: "aqz-KE-bpKQ", name: "Again", tmdb: 910104, movie: true, year: 2027, art: "asset:again-backdrop", genres: ["Drama"],
              why: "Coming 14 January", rating: nil, short: false, kind: "Official trailer", overview: "A woman wakes on the same morning, and each time one small thing is different."),
        Entry(id: "sample-0005", live: "eRsGyueVLvQ", name: "A Very Long Title About the Lighthouse at the End of the World", tmdb: 910105, movie: true, year: 2025, art: "asset:frieren-backdrop", genres: ["Documentary", "History"],
              why: nil, rating: 7.2, short: false, kind: "Clip", overview: ""),
    ]
    static func clips(_ tab: CinesTab) -> [CinesClip] {
        let chosen = switch tab {
        case .forYou: entries
        case .shows: entries.filter { !$0.movie }
        case .movies: entries.filter(\.movie)
        case .anime: [Entry]()
        }
        return chosen.enumerated().filter { !live || $0.offset < 3 }.map { _, entry in clip(entry) }
    }
    private static func clip(_ entry: Entry) -> CinesClip {
        CinesClip(id: live ? entry.live : entry.id, kind: entry.kind, name: entry.name, year: entry.year, route: CatalogRoute(kind: entry.movie ? .movie : .tv, id: entry.tmdb), anime: false,
                  genres: entry.genres, poster: nil, backdrop: entry.art, short: entry.short, video: entry.kind, why: entry.why, rating: entry.rating, overview: entry.overview)
    }
    /// Two more of the first title's, sideways.
    static func sides(_ clip: CinesClip) -> [CinesClip] {
        guard !live, clip.id == "sample-0001" else { return [] }
        return [("sample-001b", "Clip"), ("sample-001c", "Featurette")].map { id, kind in
            CinesClip(id: id, kind: kind, name: clip.name, year: clip.year, route: clip.route, anime: false, genres: clip.genres, poster: nil, backdrop: clip.backdrop, video: kind + " " + id, why: clip.why, rating: clip.rating, overview: clip.overview)
        }
    }
    static func still(_ id: String) -> String? {
        guard on || trailer, !live else { return nil }
        if id == "sample-001b" { return "asset:frieren-backdrop" }
        if id == "sample-001c" { return "asset:night-backdrop" }
        return entries.first { $0.id == id }?.art
    }

    /// The same, a minute long (a title's trailer: opened, turned and watched to its end).
    static let longPage = page.replacingOccurrences(of: "at>=20", with: "at>=60").replacingOccurrences(of: "at=20;", with: "at=60;").replacingOccurrences(of: "d:20}", with: "d:60}")
    /// Plays any video as a 20-second moving picture, wide or (for a Short) tall, with its time on it.
    static let page = """
    <!DOCTYPE html><html><head><meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,viewport-fit=cover">
    <style>html,body{margin:0;width:100%;height:100%;overflow:hidden;background:transparent}canvas{width:100%;height:100%;object-fit:contain}</style></head><body><canvas id="c" width="640" height="360"></canvas><script>
    var c=document.getElementById('c'),x=c.getContext('2d'),id='',at=0,on=false,rate=1,last=0,muted=true,turn=0;
    function send(m){m.n=turn;window.webkit.messageHandlers.cines.postMessage(m)}
    function draw(){var now=Date.now(),d=(now-last)/1000;last=now;if(on){at+=d*rate;if(at>=20){at=20;on=false;send({e:'state',v:0})}}
      var g=x.createLinearGradient(0,0,c.width,c.height),h=(id.charCodeAt(id.length-1)*47)%360;g.addColorStop(0,'hsl('+h+',55%,34%)');g.addColorStop(1,'hsl('+(h+60)+',60%,16%)');
      x.fillStyle=g;x.fillRect(0,0,c.width,c.height);x.fillStyle='rgba(255,255,255,.85)';x.beginPath();x.arc(c.width/2+Math.cos(at)*c.width*.3,c.height/2+Math.sin(at*2)*c.height*.2,26,0,7);x.fill();
      x.font='600 26px -apple-system';x.fillText(at.toFixed(1)+(rate>1?'  2x':'')+(muted?'':'  sound'),18,38);x.strokeStyle='rgba(255,255,255,.5)';x.strokeRect(1,1,c.width-2,c.height-2);}
    var player={loadVideoById:function(v,s){id=v;at=s||0;rate=1;on=false;var tall=v==='sample-0003';c.width=tall?360:640;c.height=tall?640:360;setTimeout(function(){if(id===v)player.playVideo()},250)},
      playVideo:function(){on=true;send({e:'state',v:1})},pauseVideo:function(){on=false;send({e:'state',v:2})},stopVideo:function(){on=false},
      seekTo:function(t){at=t;send({e:'time',t:at,d:20})},mute:function(){muted=true},unMute:function(){muted=false},setPlaybackRate:function(r){rate=r}};
    last=Date.now();setInterval(draw,33);setInterval(function(){if(on)send({e:'time',t:at,d:20})},200);send({e:'ready'});
    </script></body></html>
    """
}
#endif
