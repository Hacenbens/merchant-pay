import { useTranslation } from "react-i18next";

/** Translated text node, for vendored UI components that render labels outside our own pages. */
export function Tr({ k }: { k: string }) {
  const { t } = useTranslation();
  return <>{t(k)}</>;
}
