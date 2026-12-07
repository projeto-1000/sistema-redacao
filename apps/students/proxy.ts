import { NextResponse, type NextRequest } from "next/server";
import { updateSession } from "@/lib/session";

export async function proxy(request: NextRequest) {
  // This machine endpoint authenticates its own bearer secret, without a student session.
  if (request.nextUrl.pathname === "/api/ai-corrections/process") {
    return NextResponse.next();
  }
  if (request.nextUrl.pathname.startsWith("/api/webhooks")) {
    return NextResponse.next();
  }

  if (
    request.nextUrl.pathname.startsWith("/api/auth/confirm") ||
    request.nextUrl.pathname.startsWith("/api/auth/callback")
  ) {
    return NextResponse.next();
  }

  return await updateSession(request);
}

export const config = {
  matcher: [
    "/((?!_next/static|_next/image|favicon.ico|api/webhooks|.*\\.(?:svg|png|jpg|jpeg|gif|webp)$).*)",
  ],
};
