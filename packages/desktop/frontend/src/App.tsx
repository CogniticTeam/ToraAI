import { QueryClientProvider } from '@tanstack/react-query';
import { lazy, Suspense } from 'react';
import { Toaster } from 'sonner';

import { AccountPresence } from '@/components/auth/AccountPresence';
import { LogoLoader } from '@/components/auth/LoginAnimation';
import { LoginGate } from '@/components/auth/LoginGate';
import { RequiredUpdate } from '@/components/auth/RequiredUpdate';
import { WindowDragRegion } from '@/components/layout/WindowDragRegion';
import {HotUIBridge,HotUIErrorBoundary} from '@/components/updates/HotUIBridge';
import { queryClient } from '@/lib/query-client';

// 登录页只加载认证所需代码，工作区在身份校验通过后再载入。
const Workspace = lazy(() => import('./Workspace'));
const WhatsNew = lazy(() => import('@/components/updates/ReleaseNotesDialog').then(module => ({ default: module.WhatsNewAfterUpdate })));

export default function App() {
	return (
		<QueryClientProvider client={queryClient}>
			<HotUIBridge />
			<WindowDragRegion data-testid="global-window-drag-region" className="fixed inset-x-0 top-0 z-[200] h-4" />
			<HotUIErrorBoundary><RequiredUpdate>
				<LoginGate>
					{/* Wait for the startup session check before polling or opening account events. */}
					<AccountPresence>
						<Suspense fallback={<div className="grid h-screen place-items-center bg-background"><LogoLoader /></div>}>
							<Workspace />
							<WhatsNew />
						</Suspense>
					</AccountPresence>
				</LoginGate>
			</RequiredUpdate></HotUIErrorBoundary>
			<Toaster richColors position="top-right" />
		</QueryClientProvider>
	);
}
