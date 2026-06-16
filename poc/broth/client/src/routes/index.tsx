import { createFileRoute, Navigate } from "@tanstack/react-router";

declare const __ONTOLOGIES_FF__: boolean;

export const Route = createFileRoute("/")({
  component: () => (
    <Navigate to={__ONTOLOGIES_FF__ ? "/ontologies" : "/projects"} />
  ),
});
