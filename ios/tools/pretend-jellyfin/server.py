"""A pretend Jellyfin server for testing JellySpace: made-up libraries, watch state in memory, one sample video.
usage: server.py PORT NAME ID   (start.sh makes the sample video and starts them; needs ffmpeg). /__log lists what was asked, /__reset starts again."""
import datetime, hashlib, json, os, random, re, struct, subprocess, sys, threading, urllib.parse, urllib.request, zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
PORT, NAME, SID = int(sys.argv[1]), sys.argv[2], sys.argv[3]
KEY = "test-key"; TICK = 10_000_000
R = random.Random(7)
real = json.load(open("titles.json", encoding="utf8"))
TMDB = {"Dune: Part Two":693134,"Arrival":329865,"Interstellar":157336,"Blade Runner 2049":335984,"Past Lives":666277,"Parasite":496243,"Inception":27205,"Oppenheimer":872585,"Your Name":372058,"Spirited Away":129,"Ex Machina":264660,"Her":152601,"Whiplash":244786,"Knives Out":546554,"Suzume":916224,"Weathering with You":568160,"A Silent Voice":378064,"The Martian":286217,"Gravity":49047,"Annihilation":300668,"The Dark Knight":155,
 "Severance":95396,"Frieren: Beyond Journey's End":209867,"Call of the Night":138357,"18 Again":110534,"Dark":70523,"The Bear":136315,"Shogun":126308,"Arcane":94605,"Attack on Titan":1429,"Crash Landing on You":94796,"Reply 1988":64010,"Vincenzo":117376,"Silo":125988,"Andor":83867,"Mob Psycho 100":67075,"Spy x Family":120089,"Violet Evergarden":75214,"The Apothecary Diaries":220542,"Better Call Saul":60059,"Devs":81349,"Fringe":1705,"Black Mirror":42009,"Demon Slayer":85937,"Vinland Saga":90802}
ANIME = {"Frieren: Beyond Journey's End","Call of the Night","Attack on Titan","Mob Psycho 100","Spy x Family","Violet Evergarden","The Apothecary Diaries","Demon Slayer","Vinland Saga","Arcane"}
G = {"Dune: Part Two":["Science Fiction","Adventure"],"Arrival":["Science Fiction","Drama"],"Interstellar":["Science Fiction","Drama"],"Blade Runner 2049":["Science Fiction","Thriller"],"Past Lives":["Romance","Drama"],"Parasite":["Thriller","Comedy"],"Inception":["Science Fiction","Action"],"Oppenheimer":["History","Drama"],"Your Name":["Animation","Romance"],"Spirited Away":["Animation","Fantasy"],"Ex Machina":["Science Fiction","Thriller"],"Her":["Romance","Science Fiction"],"Whiplash":["Drama","Music"],"Knives Out":["Mystery","Comedy"],"Suzume":["Animation","Fantasy"],"Weathering with You":["Animation","Romance"],"A Silent Voice":["Animation","Drama"],"The Martian":["Science Fiction","Adventure"],"Gravity":["Science Fiction","Thriller"],"Annihilation":["Science Fiction","Horror"],"The Dark Knight":["Action","Crime"]}
ALL = ["Action","Adventure","Animation","Comedy","Crime","Documentary","Drama","Family","Fantasy","History","Horror","Music","Mystery","Romance","Science Fiction","Thriller","War"]
PEOPLE = [("Denis Villeneuve","Director"),("Christopher Nolan","Director"),("Makoto Shinkai","Director"),("Bong Joon Ho","Director"),("Amy Adams","Actor"),("Ryan Gosling","Actor"),("Cillian Murphy","Actor"),("Zendaya","Actor"),("Song Kang-ho","Actor"),("Greta Lee","Actor"),("Oscar Isaac","Actor"),("Ana de Armas","Actor")]
# What a real server says of a person: most have a birthday and a birthplace, one is all long words, one is only a name.
def person(name):
    d = {"Id":h("person",name),"Name":name,"Type":"Person","ImageTags":{},"ProviderIds":{}}
    n = [x for x,_ in PEOPLE].index(name)
    if n % 4 == 3: return d
    d.update({"Overview":name+" has worked in film since the nineties, first on small stages and then in some very large pictures. The parts have been comic, tragic and everything between, and the reviews mostly kind. Nobody has counted them all.","PremiereDate":f"19{60+n:02}-0{1+n%9}-1{n%9}T00:00:00.0000000Z","ProductionLocations":["Snainton, North Riding of Yorkshire, England, UK"],"ImageTags":{"Primary":"p1"},"ProviderIds":{"Tmdb":"990005" if n % 2 else "990001"}})
    if n % 4 == 2: d.update({"EndDate":"2020-02-29T00:00:00.0000000Z","ProductionLocations":["Llanfairpwllgwyngyllgogerychwyrndrobwllllantysiliogogogoch, Isle of Anglesey, Wales, United Kingdom"]})
    return d

def h(*a): return hashlib.md5("|".join(map(str,(SID,)+a)).encode()).hexdigest()
def iso(d): return d.strftime("%Y-%m-%dT%H:%M:%S.0000000Z")
NOW = datetime.datetime.now(datetime.timezone.utc)
def fill():
    global items, order, pics, log, marks
    items, order, pics, log, marks = {}, [], {}, [], {}
    def add(i): items[i["Id"]] = i; order.append(i["Id"]); return i
    for key, name, kind in LIBS: add({"Id":h(key),"Name":name,"Type":"CollectionFolder","CollectionType":kind,"IsFolder":True,"ImageTags":{},"_lib":None,"_marks":{}})
    def title(name, t, lib, kind, year, genres, n, big=None, bg=None):
        i = {"Id":h(kind,name),"Name":name,"SortName":re.sub(r"^(the|a|an) ","",name.lower()),"Type":kind,"ProductionYear":year,"PremiereDate":f"{year}-{1+n%12:02}-{1+n%27:02}T00:00:00.0000000Z","Genres":genres,
             "Overview":f"{name} follows a small group of people through one long season, and what they find out about each other on the way.",
             "OfficialRating":["PG-13","R","PG","TV-14"][n%4],"CommunityRating":t,"CriticRating":60+n%39,"ProviderIds":{"Tmdb":str(TMDB[name])} if name in TMDB else {},
             "Studios":[{"Name":["A24","Toho","Studio Dragon","Warner Bros."][n%4],"Id":h("studio",n%4)}],"DateCreated":iso(NOW-datetime.timedelta(days=n*2,hours=3)),"Tags":[["space","time travel"],["slice of life","school"],["family"],["heist","detective"]][n%4],
             "ImageTags":{"Primary":"p1"},"BackdropImageTags":["b1"] if (bg or big) else [],"PrimaryImageAspectRatio":0.6667,"_lib":lib,"_people":[PEOPLE[(n+k*5)%len(PEOPLE)] for k in range(5)],"_marks":{}}
        pics[i["Id"]] = {"Primary":big,"Backdrop":bg or big}
        return add(i)
    films = [(k,v) for k,v in real.items() if v["k"]=="Film"]; shows = [(k,v) for k,v in real.items() if v["k"]!="Film"]
    shots = [v["bg"] for _,v in shows if v["bg"]]
    n = 0
    for k,v in films:
        i = title(k, v["s"] or round(7+R.random()*1.8,1), h("films"), "Movie", int(v["y"]), G.get(k,["Drama"]), n, v["big"], shots[(n*5)%len(shots)]); video(i, 60*(95+n*3%70)); n += 1
    words1 = "Amber Broken Cold Distant Empty Falling Golden Hollow Iron Jade Kind Last Midnight Northern Open Paper Quiet Red Silent Third Under Velvet Winter Yellow Zero".split()
    words2 = "Station River House Letter Garden Signal".split()
    for a in words1:
        for b in words2:
            i = title(f"{a} {b}", round(5+R.random()*4,1), h("films"), "Movie", 1980+R.randrange(46), R.sample(ALL,2), n); video(i, 60*(80+R.randrange(70))); n += 1
    for k,v in shows:
        lib = h("anime") if k in ANIME else h("shows")
        s = title(k, v["s"], lib, "Series", int(v["y"]), ["Animation","Fantasy"] if k in ANIME else R.sample(["Drama","Science Fiction","Mystery","Comedy","Crime","Romance"],2), n, v["big"], v["bg"]); n += 1
        s["IsFolder"] = True; s["Status"] = "Ended"
        for sn in (1,2):
            se = add({"Id":h("season",k,sn),"Name":f"Season {sn}","Type":"Season","IndexNumber":sn,"SeriesId":s["Id"],"SeriesName":k,"IsFolder":True,"ParentId":s["Id"],"ImageTags":{"Primary":"p1"},"SeriesPrimaryImageTag":"p1","ProductionYear":int(v["y"])+sn-1,"_lib":lib,"_marks":{}})
            pics[se["Id"]] = {"Primary":v["big"]}
            for en in range(1,9):
                e = {"Id":h("ep",k,sn,en),"Name":["Pilot","What We Keep","The Long Way","A Small Favour","Rain","Two Letters","Halfway","Home Again"][en-1],"Type":"Episode","IndexNumber":en,"ParentIndexNumber":sn,"SeriesId":s["Id"],"SeriesName":k,"SeasonId":se["Id"],"SeasonName":se["Name"],
                     "SeriesPrimaryImageTag":"p1","ParentBackdropItemId":s["Id"],"ParentBackdropImageTags":["b1"],"ImageTags":{"Primary":"p1"},"Overview":"An old promise comes due, and nobody agrees on what was said.","ProductionYear":int(v["y"])+sn-1,"PremiereDate":f"{int(v['y'])+sn-1}-02-{en*3:02}T00:00:00.0000000Z",
                     "DateCreated":s["DateCreated"],"ProviderIds":{},"CommunityRating":8.0,"PrimaryImageAspectRatio":1.7778,"_lib":lib,"_marks":{}}
                pics[e["Id"]] = {"Primary":v["bg"] or v["big"]}; add(e); video(e, 60*(24 if k in ANIME else 48))
    for k in range(6):
        i = title(["Beach day","Birthday cake","First snow","Garden party","Road trip","School play"][k], None, h("home"), "Video", 2024, [], n); i["ProviderIds"] = {}; i["Tags"] = [["holiday","family"],["birthday"],["snow"]][k%3]; i["PrimaryImageAspectRatio"] = 1.7778; video(i, 90+k*40); n += 1
    for k,(name,members) in enumerate([("Denis Villeneuve",["Dune: Part Two","Arrival","Blade Runner 2049"]),("Makoto Shinkai",["Your Name","Suzume","Weathering with You"])]):
        c = title(name+" Collection", 8.1, None, "BoxSet", 2020, [], n, real[members[0]]["big"], shots[k]); c["IsFolder"] = True; c["_members"] = [h("Movie",m) for m in members]; c["ChildCount"] = 3; n += 1
    # Watched, part watched and favourites, as a real library has.
    def m(kind, name, **kw): items[h(kind,name) if kind != "ep" else h("ep",*name)]["_marks"].update(kw)
    day = lambda d: iso(NOW-datetime.timedelta(days=d))
    for d,k in enumerate(["Arrival","Interstellar","Inception","Her","Your Name"]): m("Movie",k,Played=True,LastPlayedDate=day(3+d*4),PlayCount=1)
    m("Movie","Dune: Part Two",PlaybackPositionTicks=52*TICK,LastPlayedDate=day(1)); m("Movie","Gravity",PlaybackPositionTicks=60*TICK,LastPlayedDate=day(2))
    for k in ("Past Lives","Whiplash"): m("Movie",k,IsFavorite=True)
    m("Series","Severance",IsFavorite=True)
    for e in range(1,4): m("ep",("Severance",1,e),Played=True,LastPlayedDate=day(4-e*.1))
    for e in range(1,6): m("ep",("Frieren: Beyond Journey's End",1,e),Played=True,LastPlayedDate=day(1.5-e*.1))
    m("ep",("Silo",1,1),PlaybackPositionTicks=20*TICK,LastPlayedDate=day(.5))
STREAMS = [{"Type":"Video","Index":0,"Codec":"h264","Width":1280,"Height":720,"VideoRangeType":"SDR","RealFrameRate":24,"DisplayTitle":"720p H264 SDR"},
 {"Type":"Audio","Index":1,"Codec":"aac","Language":"eng","Channels":2,"ChannelLayout":"stereo","DisplayTitle":"English - AAC - Stereo","IsDefault":True},
 {"Type":"Audio","Index":2,"Codec":"aac","Language":"jpn","Channels":2,"ChannelLayout":"stereo","DisplayTitle":"Japanese - AAC - Stereo","IsDefault":False},
 {"Type":"Subtitle","Index":3,"Codec":"subrip","Language":"eng","DisplayTitle":"English - SUBRIP","IsDefault":False,"IsForced":False,"IsExternal":False,"IsTextSubtitleStream":True},
 {"Type":"Subtitle","Index":4,"Codec":"subrip","Language":"spa","DisplayTitle":"Spanish - SUBRIP - External","IsDefault":False,"IsForced":False,"IsExternal":True,"IsTextSubtitleStream":True}]
SIZE = os.path.getsize("film.mkv") if os.path.exists("film.mkv") else 0
def video(i, seconds):
    i["RunTimeTicks"] = LENGTH*TICK; i["Path"] = f"/media/{i['Name']}.mkv"; i["Width"], i["Height"] = 1280, 720; i["MediaType"] = "Video"
LENGTH = 120
LIBS = [("films","Films","movies"),("shows","Shows","tvshows"),("anime","Anime","tvshows"),("home","Home Videos","homevideos")]
def kids(i): return [items[x] for x in order if items[x].get("SeriesId") == i["Id"] and items[x]["Type"] == "Episode"]
def state(i):
    d = {"PlaybackPositionTicks":0,"PlayCount":0,"IsFavorite":False,"Played":False,"Key":i["Id"], **i["_marks"]}
    if i["Type"] in ("Series","Season"):
        eps = kids(i) if i["Type"]=="Series" else [items[x] for x in order if items[x].get("SeasonId")==i["Id"]]
        left = sum(1 for e in eps if not e["_marks"].get("Played")); d["UnplayedItemCount"] = left; d["Played"] = left == 0
    if d["PlaybackPositionTicks"]: d["PlayedPercentage"] = min(99, d["PlaybackPositionTicks"]/max(1,i.get("RunTimeTicks",1))*100)
    return d
def out(i, detail=False):
    d = {k:v for k,v in i.items() if not k.startswith("_")}; d["UserData"] = state(i); d["ServerId"] = SID
    # (Jellyfin's lists leave the picture's size out unless it's asked for.)
    if not detail: d.pop("Width", None); d.pop("Height", None)
    if i["Type"]=="Series": d["RecursiveItemCount"] = len(kids(i))
    if "RunTimeTicks" in i and i["Type"] in ("Movie","Episode","Video"):
        if detail:
            src = {"Id":i["Id"],"Name":i["Name"],"Size":SIZE,"Bitrate":2_600_000,"Container":"mkv","MediaStreams":STREAMS,"MediaAttachments":[]}
            d["MediaSources"] = [src]; d["MediaStreams"] = STREAMS
            d["Chapters"] = [{"StartPositionTicks":k*30*TICK,"Name":n} for k,n in enumerate(["Opening","The letter","Rain","The way home"])]
    if detail and i["Type"] in ("Movie","Series"):
        d["People"] = [{"Id":h("person",p),"Name":p,"Role":"Role "+str(k+1) if kind=="Actor" else "","Type":kind,"PrimaryImageTag":None} for k,(p,kind) in enumerate(i["_people"])]
        d["GenreItems"] = [{"Name":g,"Id":h("genre",g)} for g in i["Genres"]]; d["RemoteTrailers"] = []
    return d
def png(seed, w, hh):
    r = random.Random(seed); a,b = [tuple(r.randrange(30,200) for _ in range(3)) for _ in range(2)]
    rows = b"".join(b"\0"+bytes(int(a[c]+(b[c]-a[c])*y/hh)//(1+(x//24+y//24)%7==0) if False else int(a[c]+(b[c]-a[c])*y/hh) for x in range(w) for c in range(3)) for y in range(hh))
    chunk = lambda t,d: struct.pack(">I",len(d))+t+d+struct.pack(">I",zlib.crc32(t+d))
    return b"\x89PNG\r\n\x1a\n"+chunk(b"IHDR",struct.pack(">IIBBBBB",w,hh,8,2,0,0,0))+chunk(b"IDAT",zlib.compress(rows,6))+chunk(b"IEND",b"")
os.makedirs("pics", exist_ok=True); lock = threading.Lock(); locks = {}
def picture(url, side):
    name = hashlib.md5(url.encode()).hexdigest(); src, small = f"pics/{name}", f"pics/{name}-{side}.jpg"
    with lock: mine = locks.setdefault(name, threading.Lock())
    with mine:
        if not os.path.exists(small):
            if not os.path.exists(src):
                q = urllib.request.Request(url, headers={"User-Agent":"Mozilla/5.0 (test fixture)"})
                data = urllib.request.urlopen(q, timeout=20).read(); open(src,"wb").write(data)
            subprocess.run(["sips","-s","format","jpeg","-Z",str(side),src,"--out",small],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
    return open(small,"rb").read()
SRT = {"en":"I kept the letter.","es":"Guardé la carta."}
def srt(word): return "\n".join(f"{k+1}\n00:{(k*4)//60:02}:{(k*4)%60:02},000 --> 00:{(k*4+3)//60:02}:{(k*4+3)%60:02},500\n{word} {k+1}\n" for k in range(29))
def pick(q, pool):
    g = lambda k: q.get(k.lower())
    if g("Ids"): want = g("Ids").split(","); pool = [items[x] for x in want if x in items]
    elif g("ParentId"):
        p = items.get(g("ParentId"))
        if p is None: pool = []
        elif "_members" in p: pool = [items[x] for x in p["_members"]]
        elif p["Type"]=="CollectionFolder":
            pool = [i for i in pool if i["_lib"]==p["Id"]]
            if g("Recursive")!="true": pool = [i for i in pool if i["Type"] in ("Movie","Series","Video")]
        elif p["Type"]=="Series": pool = [i for i in pool if i.get("SeriesId")==p["Id"]]
        elif p["Type"]=="Season": pool = [i for i in pool if i.get("SeasonId")==p["Id"]]
    elif g("Recursive")!="true" and not g("SearchTerm"): pool = [i for i in pool if i["Type"]=="CollectionFolder"]
    if g("IncludeItemTypes"): t = g("IncludeItemTypes").split(","); pool = [i for i in pool if i["Type"] in t]
    if g("MediaTypes"): pool = [i for i in pool if i.get("MediaType") in g("MediaTypes").split(",")]
    if g("SearchTerm"): s = g("SearchTerm").lower(); pool = [i for i in pool if s in i["Name"].lower()]
    if g("Genres"): t = g("Genres").split("|"); pool = [i for i in pool if set(t)&set(i.get("Genres",[]))]
    if g("GenreIds"): t = g("GenreIds").replace("|",",").split(","); pool = [i for i in pool if any(h("genre",x) in t for x in i.get("Genres",[]))]
    if g("Tags"): t = g("Tags").split("|"); pool = [i for i in pool if set(t)&set(i.get("Tags",[]))]
    if g("PersonIds"): t = g("PersonIds").split(","); pool = [i for i in pool if any(h("person",x[0]) in t for x in i.get("_people",[]))]
    if g("StudioIds"): t = g("StudioIds").split(","); pool = [i for i in pool if any(x["Id"] in t for x in i.get("Studios",[]))]
    if g("Years"): t = g("Years").split(","); pool = [i for i in pool if str(i.get("ProductionYear")) in t]
    if g("MinCommunityRating"): pool = [i for i in pool if (i.get("CommunityRating") or 0) >= float(g("MinCommunityRating"))]
    if g("NameLessThan"): pool = [i for i in pool if i.get("SortName",i["Name"].lower()) < g("NameLessThan").lower()]
    for f in (g("Filters") or "").split(","):
        if f=="IsFavorite": pool = [i for i in pool if state(i)["IsFavorite"]]
        if f=="IsUnplayed": pool = [i for i in pool if not state(i)["Played"]]
        if f=="IsPlayed": pool = [i for i in pool if state(i)["Played"]]
        if f=="IsResumable": pool = [i for i in pool if state(i)["PlaybackPositionTicks"]]
    # One direction for each thing sorted by, as Jellyfin reads it (the first where one is missing).
    sorts, ways = (g("SortBy") or "SortName").split(","), (g("SortOrder") or "Ascending").split(",")
    for n, s in reversed(list(enumerate(sorts))):
        down = (ways[n] if n < len(ways) else ways[0]).startswith("Desc")
        if s=="Random": random.shuffle(pool); continue
        key = {"DateCreated":lambda i:i.get("DateCreated",""),"PremiereDate":lambda i:i.get("PremiereDate",""),"ProductionYear":lambda i:i.get("ProductionYear") or 0,"CommunityRating":lambda i:i.get("CommunityRating") or 0,"CriticRating":lambda i:i.get("CriticRating") or 0,"Runtime":lambda i:i.get("RunTimeTicks") or 0,"DatePlayed":lambda i:i["_marks"].get("LastPlayedDate",""),"IsFolder":lambda i:i["Type"]=="Folder"}.get(s, lambda i:i.get("SortName",i["Name"].lower()))
        pool = sorted(pool, key=key, reverse=down)
    return pool
def page(pool, q, detail=False):
    start = int(q.get("startindex") or 0); limit = q.get("limit"); cut = pool[start:start+int(limit)] if limit else pool[start:]
    return {"Items":[out(i,detail) for i in cut],"TotalRecordCount":len(pool),"StartIndex":start}
def nextup(q):
    found = []
    for x in order:
        s = items[x]
        if s["Type"]!="Series" or (q.get("seriesid") and q["seriesid"]!=x): continue
        eps = kids(s); seen = [k for k,e in enumerate(eps) if e["_marks"].get("Played")]
        if not seen and not q.get("seriesid"): continue
        k = (seen[-1]+1) if seen else 0
        if k < len(eps) and not (q.get("enableresumable")=="false" and eps[k]["_marks"].get("PlaybackPositionTicks")): found.append((eps[seen[-1]]["_marks"]["LastPlayedDate"] if seen else "",eps[k]))
    return [e for _,e in sorted(found,key=lambda f:f[0],reverse=True)]
class H(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def log_message(self,*a): pass
    def send(self, data, kind="application/json", code=200, extra={}):
        if not isinstance(data,(bytes,bytearray)): data = json.dumps(data).encode()
        self.send_response(code); self.send_header("Content-Type",kind); self.send_header("Content-Length",str(len(data)))
        for k,v in extra.items(): self.send_header(k,v)
        self.end_headers()
        if self.command!="HEAD":
            try: self.wfile.write(data)
            except OSError: pass
    def file(self, path, kind, slow=0):
        size = os.path.getsize(path); m = re.fullmatch(r"bytes=(\d+)-(\d*)", self.headers.get("Range","")); a = int(m[1]) if m else 0; b = min(int(m[2]),size-1) if m and m[2] else size-1
        if a>b: return self.send(b"","text/plain",416)
        self.send_response(206 if m else 200); self.send_header("Content-Type",kind); self.send_header("Accept-Ranges","bytes"); self.send_header("ETag",'"film"'); self.send_header("Content-Length",str(b-a+1))
        if m: self.send_header("Content-Range",f"bytes {a}-{b}/{size}")
        self.end_headers()
        if self.command=="HEAD": return
        import time
        with open(path,"rb") as f:
            f.seek(a); left = b-a+1
            while left:
                part = f.read(min(1<<18,left)); left -= len(part)
                try: self.wfile.write(part)
                except OSError: return
                if slow: time.sleep(slow)
    def do_HEAD(self): self.go()
    def do_GET(self): self.go()
    def do_POST(self): self.go()
    def do_DELETE(self): self.go()
    def go(self):
        u = urllib.parse.urlsplit(self.path); q = {k.lower():v for k,v in urllib.parse.parse_qsl(u.query)}; p = u.path.strip("/"); w = p.split("/")
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        if p=="__log": return self.send(log)
        if p=="__reset": fill(); return self.send({})
        if p=="__state": return self.send({items[x]["Name"]+("" if items[x]["Type"]!="Episode" else f" {items[x]['SeriesName']} {items[x]['ParentIndexNumber']}x{items[x]['IndexNumber']}"):items[x]["_marks"] for x in order if items[x]["_marks"]})
        auth = self.headers.get("Authorization","") + self.headers.get("X-Emby-Token","")
        if p!="System/Info/Public" and not p.startswith("Items/"+(w[1] if len(w)>1 else "")+"/Images"): log.append([self.command,p,u.query.replace(KEY,"KEY")[:400],body.decode("utf8","replace")[:300],"header" if KEY in auth else "url" if q.get("apikey")==KEY else "none"])
        if p=="System/Info/Public": return self.send({"Id":SID,"ServerName":NAME,"Version":"10.10.7","ProductName":"Jellyfin Server","StartupWizardCompleted":True})
        if len(w)>3 and w[0]=="Items" and w[2]=="Images": return self.image(w[1],w[3],q)
        # As a new Jellyfin: the key in an address only as ApiKey (the old api_key is off), and asked for by
        # everything but the file itself, its subtitles and its fonts.
        free = w[0]=="Videos" and len(w)>2 and (w[2]=="stream" or len(w)>3 and w[3] in ("Subtitles","Attachments"))
        if KEY not in auth and q.get("apikey")!=KEY and not free: return self.send({},code=401)
        pool = [items[x] for x in order]
        if p=="System/Info": return self.send({"Id":SID,"ServerName":NAME,"Version":"10.10.7","OperatingSystem":"Linux","HasUpdateAvailable":False})
        if p in ("Users","Users/Me") or w[0]=="Users":
            user = {"Id":h("user"),"Name":"Sam","Policy":{"IsAdministrator":True,"IsDisabled":False,"EnableContentDeletion":True},"HasPassword":False}
            return self.send([user] if p=="Users" else user)
        if p=="Library/VirtualFolders": return self.send([{"Name":n,"CollectionType":t,"ItemId":h(k),"Locations":["/media/"+k]} for k,n,t in LIBS])
        if p=="UserViews": return self.send({"Items":[out(items[h(k)]) for k,_,_ in LIBS],"TotalRecordCount":len(LIBS)})
        if p=="Items": return self.send(page(pick(q,pool),q))
        if p=="Items/Latest":
            return self.send([out(i) for i in sorted([i for i in pool if i["_lib"]==q.get("parentid") and i["Type"] in ("Movie","Series","Video")],key=lambda i:i.get("DateCreated",""),reverse=True)[:int(q.get("limit",16))]])
        if p=="Items/Counts": return self.send({"MovieCount":sum(i["Type"]=="Movie" for i in pool),"SeriesCount":sum(i["Type"]=="Series" for i in pool),"EpisodeCount":sum(i["Type"]=="Episode" for i in pool)})
        if p=="UserItems/Resume": return self.send(page(sorted([i for i in pool if i["_marks"].get("PlaybackPositionTicks") and i["Type"] in ("Movie","Episode","Video")],key=lambda i:i["_marks"].get("LastPlayedDate",""),reverse=True),q))
        if p=="Shows/NextUp": return self.send(page(nextup(q),{k:v for k,v in q.items() if k=="limit"}))
        if p=="Movies/Recommendations": return self.send([])
        if p in ("Genres","Studios"):
            f = [i for i in pool if not q.get("parentid") or i["_lib"]==q["parentid"]]; names = sorted({g for i in f for g in (i.get("Genres",[]) if p=="Genres" else [s["Name"] for s in i.get("Studios",[])])})
            return self.send({"Items":[{"Name":g,"Id":h("genre" if p=="Genres" else "studio",g),"Type":"Genre","ImageTags":{}} for g in names],"TotalRecordCount":len(names)})
        if p=="Persons":
            s = q.get("searchterm","").lower(); f = [x for x in PEOPLE if s in x[0].lower()]
            return self.send({"Items":[{"Name":x,"Id":h("person",x),"Type":"Person","ImageTags":{}} for x,_ in f],"TotalRecordCount":len(f)})
        if len(w)==3 and w[0]=="Shows":
            s = items.get(w[1])
            if w[2]=="Seasons": return self.send(page([i for i in pool if i["Type"]=="Season" and i["SeriesId"]==w[1]],{}))
            if w[2]=="Episodes": return self.send(page([e for e in kids(s) if not q.get("seasonid") or e["SeasonId"]==q["seasonid"]],q))
        if w[0]=="UserItems" and len(w)==3:
            i = items.get(w[1])
            if not i: return self.send({},code=404)
            if self.command=="POST": i["_marks"].update({k:v for k,v in json.loads(body or b"{}").items() if v is not None})
            return self.send(state(i))
        if w[0] in ("UserPlayedItems","UserFavoriteItems"):
            on = self.command=="POST"; t = items.get(w[1])
            if not t: return self.send({},code=404)
            for i in ([t] if t["Type"] not in ("Series","Season") or w[0]=="UserFavoriteItems" else [e for e in pool if e["Type"]=="Episode" and w[1] in (e["SeriesId"],e["SeasonId"])]):
                if w[0]=="UserFavoriteItems": i["_marks"]["IsFavorite"] = on
                else: i["_marks"].update(Played=on,PlaybackPositionTicks=0,PlayCount=1 if on else 0,LastPlayedDate=q.get("dateplayed") or iso(datetime.datetime.now(datetime.timezone.utc)))
            return self.send(state(t))
        if w[0]=="MediaSegments": return self.send({"Items":[{"Id":h("seg",1),"Type":"Intro","StartTicks":8*TICK,"EndTicks":20*TICK},{"Id":h("seg",2),"Type":"Outro","StartTicks":104*TICK,"EndTicks":LENGTH*TICK}],"TotalRecordCount":2})
        if w[0]=="Items" and len(w)==3:
            if w[2]=="Similar": t = items.get(w[1]); return self.send(page([i for i in pool if i["Type"]==t["Type"] and i is not t and set(i.get("Genres",[]))&set(t.get("Genres",[]))][:int(q.get("limit",12))],{}))
            return self.send([] if w[2] in ("LocalTrailers","SpecialFeatures") else {})
        if w[0]=="Items" and len(w)==2:
            if w[1] in items: return self.send(out(items[w[1]],True))
            for x,kind in PEOPLE:
                if h("person",x)==w[1]: return self.send(person(x))
            return self.send({},code=404)
        if w[0]=="Videos":
            if p=="Videos/ActiveEncodings": return self.send({})
            if w[2]=="stream": return self.file("film.mkv","video/x-matroska",slow=float(os.environ.get("SLOW","0")) if KEY in auth else 0)
            if w[2]=="master.m3u8": return self.send(open("hls/index.m3u8","rb").read().replace(b"seg",f"/Videos/{w[1]}/hls/seg".encode()).replace(b".ts",f".ts?ApiKey={KEY}".encode()),"application/vnd.apple.mpegurl")
            if w[2]=="hls": return self.file("hls/"+os.path.basename(w[3]),"video/mp2t")
            if len(w)>4 and w[3]=="Subtitles": return self.send(srt(SRT["es" if w[4]=="4" else "en"]).encode(),"application/x-subrip")
            return self.send({},code=404)
        if w[0] in ("Sessions","ScheduledTasks","Library","System"): return self.send([] if self.command=="GET" and p!="System/ActivityLog/Entries" and p!="System/Info/Storage" else {"Items":[],"TotalRecordCount":0})
        return self.send({},code=404)
    def image(self, item, kind, q):
        side = 700 if kind=="Primary" else 1280; url = (pics.get(item) or {}).get(kind)
        head = {"Cache-Control":"max-age=86400"}
        if url:
            try: return self.send(picture(url,side),"image/jpeg",extra=head)
            except Exception as e: print("picture",url,e,flush=True)
        if item not in items: return self.send(b"","text/plain",404)
        wide = kind!="Primary" or items[item].get("PrimaryImageAspectRatio",0.66)>1
        return self.send(png(item,*((160,90) if wide else (80,120))),"image/png",extra=head)
fill()
print("ready",PORT,NAME,len(items),flush=True)
ThreadingHTTPServer.daemon_threads = True
ThreadingHTTPServer(("127.0.0.1",PORT),H).serve_forever()
