/** Image file → centre-cropped 128px JPEG data URL, small enough for the auth body limit. */
export async function fileToAvatar(file: File, maxLength = 24_000): Promise<string> {
	const url = URL.createObjectURL(file);
	try {
		const img = new Image();
		await new Promise<void>((resolve, reject) => {
			img.onload = () => resolve();
			img.onerror = () => reject(new Error('image_unreadable'));
			img.src = url;
		});
		const side = Math.min(img.naturalWidth, img.naturalHeight);
		if (!side) throw new Error('image_unreadable');
		const canvas = document.createElement('canvas');
		canvas.width = canvas.height = 128;
		canvas.getContext('2d')!.drawImage(
			img,
			(img.naturalWidth - side) / 2, (img.naturalHeight - side) / 2, side, side,
			0, 0, 128, 128,
		);
		let dataUrl = canvas.toDataURL('image/jpeg', 0.85);
		for (let quality = 0.7; dataUrl.length > maxLength && quality > 0.3; quality -= 0.15) {
			dataUrl = canvas.toDataURL('image/jpeg', quality);
		}
		if (dataUrl.length > maxLength) throw new Error('image_too_large');
		return dataUrl;
	} finally {
		URL.revokeObjectURL(url);
	}
}
