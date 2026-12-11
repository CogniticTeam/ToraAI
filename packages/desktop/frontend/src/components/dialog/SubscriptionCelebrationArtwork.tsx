import { useIsPresent } from 'framer-motion';
import { useEffect, useRef } from 'react';

import artwork from '../../../../../../ios/Covey/Resources/CoveySubscriptionStrokes.json';
import type { MotionMode } from '@/hooks/useMotionSettings';

type EffectiveMotion = Exclude<MotionMode, 'system'>;
type Track = typeof artwork.mark;
type Point = { x: number; y: number };
type Sample = Point & { distance: number };

const clamp = (value: number) => Math.min(1, Math.max(0, value));
const progress = (time: number, start: number, end: number) => clamp((time - start) / (end - start));
const smooth = (value: number) => value * value * (3 - 2 * value);
const mix = (start: number, end: number, amount: number) => start + (end - start) * amount;

function prepare(track: Track) {
	let length = 0;
	const strokes = track.strokes.map(stroke => {
		let [x, y] = stroke.start;
		const path = new Path2D();
		path.moveTo(x, y);
		const samples: Sample[] = [{ x, y, distance: length }];

		for (const [ax, ay, bx, by, endX, endY] of stroke.curves) {
			path.bezierCurveTo(ax, ay, bx, by, endX, endY);
			for (let index = 1; index <= 14; index += 1) {
				const t = index / 14;
				const s = 1 - t;
				const nextX = s ** 3 * x + 3 * s ** 2 * t * ax + 3 * s * t ** 2 * bx + t ** 3 * endX;
				const nextY = s ** 3 * y + 3 * s ** 2 * t * ay + 3 * s * t ** 2 * by + t ** 3 * endY;
				const previous = samples[samples.length - 1];
				length += Math.hypot(nextX - previous.x, nextY - previous.y);
				samples.push({ x: nextX, y: nextY, distance: length });
			}
			x = endX;
			y = endY;
		}
		return { samples, path };
	});
	return { ...track, strokes, length };
}

const writing = artwork.writing.map(prepare);
const mark = prepare(artwork.mark);

function drawTrack(ctx: CanvasRenderingContext2D, track: ReturnType<typeof prepare>, time: number) {
	const amount = progress(time, track.startAt, track.endAt);
	if (amount <= 0) return;
	// A running pen spends most of each stroke in motion, with a soft start and finish.
	const distance = track.length * mix(amount, smooth(amount), 0.45);
	ctx.lineWidth = track.width;
	for (const { samples, path } of track.strokes) {
		if (distance <= samples[0].distance) break;
		if (distance >= samples[samples.length - 1].distance) {
			ctx.stroke(path);
			continue;
		}
		ctx.beginPath();
		ctx.moveTo(samples[0].x, samples[0].y);
		for (let index = 1; index < samples.length; index += 1) {
			const current = samples[index];
			if (current.distance >= distance) {
				const previous = samples[index - 1];
				const t = (distance - previous.distance) / (current.distance - previous.distance);
				ctx.lineTo(mix(previous.x, current.x, t), mix(previous.y, current.y, t));
				break;
			}
			ctx.lineTo(current.x, current.y);
		}
		ctx.stroke();
	}
}

function paint(ctx: CanvasRenderingContext2D, width: number, height: number, time: number) {
	if (width <= 0 || height <= 0) return;
	ctx.clearRect(0, 0, width, height);
	const scale = Math.min(width / 1280, height / 396);
	const camera = mix(640, artwork.markCenterX, smooth(progress(time, 7.04, artwork.panEnd)));
	const arriving = time >= artwork.zoomEnd;
	const push = progress(time, artwork.zoomStart, artwork.zoomEnd);
	const markSettle = smooth(progress(time, artwork.zoomEnd, artwork.duration));
	const magnification = arriving ? mix(1.18, 1.08, markSettle) : 1 + 17 * push ** 2.6;
	const centerY = height * 0.49;

	ctx.save();
	ctx.translate(width / 2, centerY);
	ctx.scale(scale * magnification, scale * magnification);
	ctx.translate(-camera, -artwork.baseline);
	ctx.lineCap = 'round';
	ctx.lineJoin = 'round';
	const ink = ctx.createLinearGradient(artwork.palette.startX, 0, artwork.palette.endX, 0);
	for (const { offset, color } of artwork.palette.stops) ink.addColorStop(offset, color);
	ctx.strokeStyle = ink;
	if (!arriving) {
		for (const track of writing) drawTrack(ctx, track, time);
	}
	drawTrack(ctx, mark, time);
	ctx.restore();

	const light = arriving ? 1 - smooth(progress(time, artwork.zoomEnd, 14.33)) : smooth(progress(time, 13.24, artwork.zoomEnd));
	if (light > 0) {
		ctx.fillStyle = `rgba(255, 253, 249, ${light})`;
		ctx.fillRect(0, 0, width, height);
	}
}

function motionSpeed(motion: EffectiveMotion) {
	return motion === 'fast' ? 1.12 : motion === 'gentle' ? 0.92 : 1;
}

export function SubscriptionCelebrationArtwork({ motion }: { motion: EffectiveMotion }) {
	const ref = useRef<HTMLCanvasElement>(null);
	const elapsed = useRef(0);
	const isPresent = useIsPresent();

	useEffect(() => {
		const canvas = ref.current;
		const ctx = canvas?.getContext('2d');
		if (!canvas || !ctx || !isPresent) return;

		let frame = 0;
		let width = 0;
		let height = 0;
		const speed = motionSpeed(motion);
		if (motion === 'off') elapsed.current = artwork.duration;
		const start = performance.now() - elapsed.current * 1000 / speed;

		const draw = () => {
			paint(ctx, width, height, elapsed.current);
			if (elapsed.current >= artwork.confirmationTime) canvas.dataset.confirmed = 'true';
			if (elapsed.current >= artwork.duration) canvas.dataset.motionPhase = 'settled';
		};
		const resize = () => {
			const bounds = canvas.getBoundingClientRect();
			const dpr = Math.min(2, window.devicePixelRatio || 1);
			width = bounds.width;
			height = bounds.height;
			canvas.width = Math.round(width * dpr);
			canvas.height = Math.round(height * dpr);
			ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
			draw();
		};
		const tick = (now: number) => {
			elapsed.current = Math.min(artwork.duration, Math.max(0, (now - start) * speed / 1000));
			draw();
			if (elapsed.current < artwork.duration) frame = requestAnimationFrame(tick);
		};

		canvas.dataset.motionPhase = elapsed.current >= artwork.duration ? 'settled' : 'playing';
		const observer = new ResizeObserver(resize);
		observer.observe(canvas);
		resize();
		if (elapsed.current < artwork.duration) frame = requestAnimationFrame(tick);
		return () => {
			observer.disconnect();
			cancelAnimationFrame(frame);
		};
	}, [isPresent, motion]);

	return <canvas ref={ref} className="tora-subscription-celebration__art" aria-hidden="true" />;
}
