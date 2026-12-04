import { common } from '@kit.AbilityKit';
import { audio } from '@kit.AudioKit';
import { media } from '@kit.MediaKit';

/**
 * 翻页短音效：使用低延迟 SoundPool 预解码驻留内存，点击/滑动瞬间 <10ms 出声；
 * 尚未加载完成或设备不支持时自动回退 AVPlayer，并带 320ms 防重入。
 */
export class PageTurnFeedback {
  private static lastPlayedAt: number = 0;
  private static pool: media.SoundPool | null = null;
  private static soundId: number = -1;
  private static loaded: boolean = false;
  private static loading: boolean = false;
  private static lastStreamId: number = -1;

  /** 在阅读页打开时提前预加载，避免首次翻页等待解码。 */
  static warmup(ctx: common.UIAbilityContext | null): void {
    if (!ctx || PageTurnFeedback.loaded || PageTurnFeedback.loading) return;
    PageTurnFeedback.loading = true;
    const renderInfo: audio.AudioRendererInfo = {
      usage: audio.StreamUsage.STREAM_USAGE_MUSIC,
      rendererFlags: 0
    };
    media.createSoundPool(2, renderInfo).then((pool: media.SoundPool): void => {
      PageTurnFeedback.pool = pool;
      pool.on('loadComplete', (id: number): void => {
        if (id === PageTurnFeedback.soundId) {
          PageTurnFeedback.loaded = true;
          PageTurnFeedback.loading = false;
        }
      });
      pool.on('error', (): void => {
        PageTurnFeedback.loading = false;
      });
      ctx.resourceManager.getRawFd('page_turn.wav').then((fd): void => {
        pool.load(fd.fd, fd.offset, fd.length).then((id: number): void => {
          PageTurnFeedback.soundId = id;
        }).catch((): void => {
          PageTurnFeedback.loading = false;
        });
      }).catch((): void => {
        PageTurnFeedback.loading = false;
      });
    }).catch((): void => {
      PageTurnFeedback.loading = false;
    });
  }

  static play(ctx: common.UIAbilityContext | null): void {
    if (!ctx) return;
    const now = Date.now();
    if (now - PageTurnFeedback.lastPlayedAt < 320) return;
    PageTurnFeedback.lastPlayedAt = now;

    if (PageTurnFeedback.pool && PageTurnFeedback.loaded && PageTurnFeedback.soundId >= 0) {
      const pool = PageTurnFeedback.pool;
      if (PageTurnFeedback.lastStreamId >= 0) {
        pool.stop(PageTurnFeedback.lastStreamId).catch((): void => {});
      }
      const params: media.PlayParameters = {
        loop: 0,
        rate: audio.AudioRendererRate.RENDER_RATE_NORMAL,
        leftVolume: 0.7,
        rightVolume: 0.7,
        priority: 1
      };
      pool.play(PageTurnFeedback.soundId, params).then((streamId: number): void => {
        PageTurnFeedback.lastStreamId = streamId;
      }).catch((): void => {
        PageTurnFeedback.playFallback(ctx);
      });
      return;
    }

    PageTurnFeedback.warmup(ctx);
    PageTurnFeedback.playFallback(ctx);
  }

  private static playFallback(ctx: common.UIAbilityContext): void {
    media.createAVPlayer().then((player: media.AVPlayer): void => {
      const cleanup = (): void => {
        player.release().catch((): void => {});
      };
      player.on('stateChange', (state: media.AVPlayerState): void => {
        if (state === 'initialized') {
          player.prepare().catch((): void => cleanup());
        } else if (state === 'prepared') {
          player.setVolume(0.7);
          player.play().catch((): void => cleanup());
        } else if (state === 'completed' || state === 'error') {
          cleanup();
        }
      });
      ctx.resourceManager.getRawFd('page_turn.wav').then((fd): void => {
        player.fdSrc = { fd: fd.fd, offset: fd.offset, length: fd.length };
      }).catch((): void => cleanup());
    }).catch((): void => {});
  }
}
