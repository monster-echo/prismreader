import { avSession } from '@kit.AVSessionKit';
import { common, wantAgent } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

export interface TtsSessionCallbacks {
  onPlay: () => void;
  onPause: () => void;
  onNext: () => void;
  onPrevious: () => void;
  onStop: () => void;
}

/**
 * 朗读的媒体会话：锁屏 / 控制中心 / 通知栏显示书名与当前句，并接住播放控制。
 * 朗读在后台继续，靠的就是这个会话 + 后台音频任务。
 */
export class TtsSession {
  private session: avSession.AVSession | null = null;
  private callbacks: TtsSessionCallbacks | null = null;
  private launchReady: boolean = false;

  async start(context: common.UIAbilityContext, assetId: string, title: string, subtitle: string,
    cover: string, callbacks: TtsSessionCallbacks): Promise<void> {
    try {
      if (!this.session) {
        this.session = await avSession.createAVSession(context, 'PrismReaderTts', 'audio');
        this.session.on('play', (): void => {
          if (this.callbacks) this.callbacks.onPlay();
        });
        this.session.on('pause', (): void => {
          if (this.callbacks) this.callbacks.onPause();
        });
        this.bindOptional();
        await this.session.activate();
      }
      this.callbacks = callbacks;
      await this.setMeta(assetId, title, subtitle, cover);
      await this.attachLaunchAbility(context);
    } catch (e) {
      const err = e as BusinessError;
      hilog.warn(0x0001, 'PrismTtsSession', 'setup failed code=%{public}d msg=%{public}s',
        err && err.code ? err.code : 0, err && err.message ? err.message : String(e));
    }
  }

  private bindOptional(): void {
    if (!this.session) return;
    try {
      this.session.on('playNext', (): void => {
        if (this.callbacks) this.callbacks.onNext();
      });
    } catch (_e) {
      // 部分设备只给播放/暂停
    }
    try {
      this.session.on('playPrevious', (): void => {
        if (this.callbacks) this.callbacks.onPrevious();
      });
    } catch (_e) {
      // Ignore
    }
    try {
      this.session.on('stop', (): void => {
        if (this.callbacks) this.callbacks.onStop();
      });
    } catch (_e) {
      // Ignore
    }
  }

  private async attachLaunchAbility(context: common.UIAbilityContext): Promise<void> {
    if (this.launchReady || !this.session) return;
    try {
      const info: wantAgent.WantAgentInfo = {
        wants: [{ bundleName: context.abilityInfo.bundleName, abilityName: context.abilityInfo.name }],
        operationType: wantAgent.OperationType.START_ABILITY,
        requestCode: 100,
        wantAgentFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG]
      };
      const agent = await wantAgent.getWantAgent(info);
      await this.session.setLaunchAbility(agent);
      this.launchReady = true;
    } catch (_e) {
      // 媒体卡片仍可控制，只是点卡片不跳转
    }
  }

  private async setMeta(assetId: string, title: string, subtitle: string, cover: string): Promise<void> {
    if (!this.session) return;
    const meta: avSession.AVMetadata = {
      assetId: assetId,
      title: title,
      subtitle: subtitle,
      artist: '棱镜阅读器',
      album: '听书',
      duration: 0
    };
    if (cover) meta.mediaImage = cover;
    await this.session.setAVMetadata(meta);
  }

  async update(assetId: string, title: string, subtitle: string, cover: string, playing: boolean): Promise<void> {
    if (!this.session) return;
    try {
      await this.setMeta(assetId, title, subtitle, cover);
      const state: avSession.AVPlaybackState = {
        state: playing ? avSession.PlaybackState.PLAYBACK_STATE_PLAY : avSession.PlaybackState.PLAYBACK_STATE_PAUSE,
        speed: 1.0
      };
      await this.session.setAVPlaybackState(state);
    } catch (e) {
      const err = e as BusinessError;
      hilog.warn(0x0001, 'PrismTtsSession', 'update failed code=%{public}d msg=%{public}s',
        err && err.code ? err.code : 0, err && err.message ? err.message : String(e));
    }
  }

  async release(): Promise<void> {
    if (!this.session) return;
    try {
      await this.session.deactivate();
      await this.session.destroy();
    } catch (_e) {
      // Ignore
    } finally {
      this.session = null;
      this.callbacks = null;
      this.launchReady = false;
    }
  }
}
