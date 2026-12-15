alter table public.dim_youtube_videos
  add column if not exists watched_intervals text not null default '[]';
