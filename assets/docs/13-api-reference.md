# API Reference

The TypeScript contracts live in `src/lib/types/camera.ts`.

## ConnectionAdapter

```ts
interface ConnectionAdapter {
	readonly id: 'wifi-direct' | 'wifi-network' | 'bluetooth' | 'simulation';
	readonly label: string;
	isSupported(): Promise<{ supported: true } | { supported: false; reason: string }>;
	getConnectionCapabilities(): { method; realCamera: boolean; canDiscover: boolean };
	discover(): Promise<{ id: string; name: string }[]>;
	connect(options: { host?: string; signal?: AbortSignal }): Promise<CameraAdapter>;
	disconnect(): Promise<void>;
	getConnectionStatus(): 'disconnected' | 'connecting' | 'connected' | 'reconnecting' | 'error';
	onConnectionLost?: (reason: string) => void;
}
```

## CameraAdapter

```ts
interface CameraAdapter {
	initialize(): Promise<void>;
	getCapabilities(): { liveView; capture; listPhotos; downloadPhoto; settings; battery: boolean };
	connect(): Promise<void>;
	disconnect(): Promise<void>;
	getStatus(): { connection: ConnectionStatus; battery?: number };
	getCameraInfo(): { model: string; manufacturer: string; firmware?: string; simulated: boolean };
	capturePhoto(): Promise<{ simulated: boolean; photo?: CameraPhoto }>;
	getLiveView(): LiveViewSource | null;
	listPhotos(): Promise<CameraPhoto[]>;
	downloadPhoto(id: string): Promise<Blob>;
	getSettings(): CameraSettings;
	updateSettings(patch: Partial<CameraSettings>): Promise<CameraSettings>;
}
```

## Using the connection manager

```ts
import { connection } from '#lib/stores/connection.svelte.js';

const ok = await connection.connect('simulation');
if (ok && connection.info?.simulated) {
	// label every value as simulated
}
await connection.disconnect();
```

## Adding a real adapter

1. Verify the protocol for the target model and cite your source.
2. Implement `ConnectionAdapter` and `CameraAdapter` in new files; never reuse mock code paths.
3. Return `simulated: false` from `getCameraInfo()` and report `battery` only from real data.
4. Register it in `createAdapters()`.
