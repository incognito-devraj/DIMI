const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const apiBase = "https://www.googleapis.com/youtube/v3";
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), {
  status,
  headers: { ...corsHeaders, "Content-Type": "application/json" },
});

async function youtube(path: string, params: Record<string, string>) {
  const key = Deno.env.get("YOUTUBE_API_KEY");
  if (!key) throw new Error("missing_api_key");
  const url = new URL(`${apiBase}/${path}`);
  url.search = new URLSearchParams({ ...params, key }).toString();
  const response = await fetch(url);
  const body = await response.json();
  if (!response.ok) {
    console.error("YouTube API request failed", response.status, body?.error?.errors?.[0]?.reason ?? "unknown");
    throw new Error(response.status === 404 ? "not_found" : "youtube_api_error");
  }
  return body;
}

const thumbnail = (thumbnails: Record<string, { url?: string }> | undefined) =>
  thumbnails?.medium?.url ?? thumbnails?.high?.url ?? thumbnails?.default?.url ?? "";

async function searchPlaylists(query: string, pageToken?: string) {
  const page = await youtube("search", {
    part: "snippet",
    type: "playlist",
    maxResults: "10",
    q: query,
    ...(pageToken ? { pageToken } : {}),
  });
  const items = Array.isArray(page.items) ? page.items : [];
  const ids = items.map((item: any) => item.id?.playlistId).filter(Boolean);
  let counts: Record<string, number> = {};
  if (ids.length) {
    const details = await youtube("playlists", {
      part: "contentDetails",
      id: ids.join(","),
      maxResults: "50",
    });
    counts = Object.fromEntries((details.items ?? []).map((item: any) => [
      item.id,
      Number(item.contentDetails?.itemCount ?? 0),
    ]));
  }
  return {
    items: items.map((item: any) => ({
      playlistId: item.id?.playlistId ?? "",
      title: item.snippet?.title ?? "",
      channelTitle: item.snippet?.channelTitle ?? "",
      thumbnail: thumbnail(item.snippet?.thumbnails),
      videoCount: counts[item.id?.playlistId],
    })),
    nextPageToken: page.nextPageToken ?? null,
  };
}

function durationSeconds(iso: string | undefined): number {
  if (!iso) return 0;
  const match = iso.match(/^PT(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?$/);
  return match ? Number(match[1] ?? 0) * 3600 + Number(match[2] ?? 0) * 60 + Number(match[3] ?? 0) : 0;
}

async function importPlaylist(playlistId: string) {
  const playlistResponse = await youtube("playlists", {
    part: "snippet,contentDetails",
    id: playlistId,
    maxResults: "1",
  });
  const playlist = playlistResponse.items?.[0];
  if (!playlist) throw new Error("not_found");

  const entries: any[] = [];
  let pageToken: string | undefined;
  do {
    const page = await youtube("playlistItems", {
      part: "snippet,contentDetails",
      playlistId,
      maxResults: "50",
      ...(pageToken ? { pageToken } : {}),
    });
    entries.push(...(page.items ?? []));
    pageToken = page.nextPageToken;
  } while (pageToken);

  const ids = entries.map((entry) => entry.contentDetails?.videoId ?? entry.snippet?.resourceId?.videoId).filter(Boolean);
  const details = new Map<string, any>();
  for (let offset = 0; offset < ids.length; offset += 50) {
    const batch = ids.slice(offset, offset + 50);
    if (!batch.length) continue;
    const response = await youtube("videos", {
      part: "snippet,contentDetails",
      id: batch.join(","),
      maxResults: "50",
    });
    for (const video of response.items ?? []) details.set(video.id, video);
  }

  const videos = entries.flatMap((entry, position) => {
    const videoId = entry.contentDetails?.videoId ?? entry.snippet?.resourceId?.videoId;
    if (!videoId) return [];
    const detail = details.get(videoId);
    const snippet = detail?.snippet ?? entry.snippet ?? {};
    const durationISO = detail?.contentDetails?.duration ?? "";
    return [{
      videoId,
      position,
      title: snippet.title ?? "Unavailable video",
      thumbnail: thumbnail(snippet.thumbnails),
      durationISO,
      durationSeconds: durationSeconds(durationISO),
    }];
  });

  const totalDurationSeconds = videos.reduce((sum, video) => sum + video.durationSeconds, 0);
  return {
    playlist: {
      playlistId,
      title: playlist.snippet?.title ?? "",
      description: playlist.snippet?.description ?? "",
      channelTitle: playlist.snippet?.channelTitle ?? "",
      thumbnail: thumbnail(playlist.snippet?.thumbnails),
      totalVideos: videos.length,
      totalDurationSeconds,
    },
    videos,
  };
}

Deno.serve(async (request) => {
  if (request.method === "OPTIONS") return new Response("ok", { headers: corsHeaders });
  if (request.method !== "POST") return json({ error: "method_not_allowed" }, 405);

  try {
    const body = await request.json();
    if (body.action === "search") {
      const query = typeof body.query === "string" ? body.query.trim() : "";
      if (query.length < 1 || query.length > 200) return json({ error: "invalid_query" }, 400);
      const pageToken = typeof body.pageToken === "string" ? body.pageToken : undefined;
      return json(await searchPlaylists(query, pageToken));
    }

    const rawUrl = typeof body.playlistUrl === "string" ? body.playlistUrl : "";
    let playlistId = "";
    try {
      playlistId = new URL(rawUrl).searchParams.get("list") ?? "";
    } catch {
      // Invalid URL is reported below.
    }
    if (!/^[A-Za-z0-9_-]{10,150}$/.test(playlistId)) return json({ error: "invalid_playlist" }, 400);
    return json(await importPlaylist(playlistId));
  } catch (error) {
    const message = error instanceof Error ? error.message : "unknown";
    if (message === "missing_api_key") return json({ error: "service_not_configured" }, 500);
    if (message === "not_found") return json({ error: "unavailable" }, 404);
    console.error("youtube-playlist failed", message);
    return json({ error: "youtube_request_failed" }, 502);
  }
});
