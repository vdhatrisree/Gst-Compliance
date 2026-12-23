import { BrowserRouter, Navigate, Route, Routes } from 'react-router-dom';
import { AuthProvider } from './contexts/AuthContext';
import { ProtectedRoute } from './components/ProtectedRoute';
import { Layout } from './components/Layout';
import { LoginPage } from './pages/LoginPage';
import { DashboardPage } from './pages/DashboardPage';
import { DocumentsPage } from './pages/DocumentsPage';
import { UploadDocumentPage } from './pages/UploadDocumentPage';
import { LicensesPage } from './pages/LicensesPage';
import { GstRecordsPage } from './pages/GstRecordsPage';
import { ReconciliationPage } from './pages/ReconciliationPage';
import { EwayBillsPage } from './pages/EwayBillsPage';
import { AdminUsersPage } from './pages/AdminUsersPage';
import { ExtractionsPage } from './pages/ExtractionsPage';
import { AiAssistantPage } from './pages/AiAssistantPage';
import { RenewalsPage } from './pages/RenewalsPage';
import { NotificationsPage } from './pages/NotificationsPage';
import { MfaSettingsPage } from './pages/MfaSettingsPage';

export default function App() {
  return (
    <AuthProvider>
      <BrowserRouter>
        <Routes>
          <Route path="/login" element={<LoginPage />} />
          <Route element={<ProtectedRoute />}>
            <Route element={<Layout />}>
              <Route path="/" element={<DashboardPage />} />
              <Route path="/documents" element={<DocumentsPage />} />
              <Route path="/upload" element={<UploadDocumentPage />} />
              <Route path="/licenses" element={<LicensesPage />} />
              <Route path="/gst-records" element={<GstRecordsPage />} />
              <Route path="/reconciliation" element={<ReconciliationPage />} />
              <Route path="/eway-bills" element={<EwayBillsPage />} />
              <Route path="/admin/users" element={<AdminUsersPage />} />
              <Route path="/extractions" element={<ExtractionsPage />} />
              <Route path="/assistant" element={<AiAssistantPage />} />
              <Route path="/renewals" element={<RenewalsPage />} />
              <Route path="/notifications" element={<NotificationsPage />} />
              <Route path="/mfa" element={<MfaSettingsPage />} />
            </Route>
          </Route>
          <Route path="*" element={<Navigate to="/" replace />} />
        </Routes>
      </BrowserRouter>
    </AuthProvider>
  );
}

