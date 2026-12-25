import { describe, beforeAll, beforeEach, afterEach, afterAll, it, expect } from '@ohos/hypium';
import { AppError, AppErrorCode, UiErrorKind } from '../main/ets/common/AppError';
import { ErrorMapper } from '../main/ets/common/ErrorMapper';
import { conflictNameWithSuffix } from '../main/ets/common/BackupContract';
import {
  canCreateAny,
  canCreateFile,
  canCreateFolder,
  canDelete,
  canMove,
  canRead,
  canRename,
  canShare,
  isReceivedShare
} from '../main/ets/common/FilePermissions';
import { CloudAccount, createEmptyAccount, createEmptyCloudFile } from '../main/ets/model/Models';
import { createEmptyPhotoAlbum } from '../main/ets/model/PhotoAlbum';
import {
  albumSharedByMe,
  albumSharedWithMe,
  canFavoriteAlbumPhoto
} from '../main/ets/common/AlbumRoles';
import { albumKeyOf, albumSortDateOf, isAlbumHomeHref } from '../main/ets/common/AlbumIdentity';
import { albumPhotoDisplayName } from '../main/ets/common/AlbumPhotoName';

export default function localUnitTest() {
  describe('localUnitTest', () => {
    beforeAll(() => {
    });
    beforeEach(() => {
    });
    afterEach(() => {
    });
    afterAll(() => {
    });
    it('assertContain', 0, () => {
      let a = 'abc';
      let b = 'b';
      expect(a).assertContain(b);
      expect(a).assertEqual(a);
    });
    it('errorMapper_hidesRawErrorText', 0, () => {
      const raw = new Error('HTTP 500 ETag mismatch range 0-1');
      const text = ErrorMapper.toUserText(raw, 1);
      expect(text.indexOf('HTTP')).assertEqual(-1);
      expect(text.indexOf('ETag')).assertEqual(-1);
      expect(text.indexOf('range')).assertEqual(-1);
    });
    it('errorMapper_keepsLocalizedAppError', 0, () => {
      const appError = new AppError(UiErrorKind.NotFound, '内容不存在', 1, 404);
      expect(ErrorMapper.kindOf(appError)).assertEqual(UiErrorKind.NotFound);
      expect(ErrorMapper.isNotFound(appError)).assertEqual(true);
      expect(ErrorMapper.isUnauthorized(appError)).assertEqual(false);
      expect(ErrorMapper.toUserText(appError, 1)).assertEqual('内容不存在');
    });
    it('appError_keepsBusinessCode', 0, () => {
      const appError = new AppError(UiErrorKind.Unknown, 'x', 0, 0, '', AppErrorCode.NoResumeData);
      expect(ErrorMapper.codeOf(appError)).assertEqual(AppErrorCode.NoResumeData);
      expect(ErrorMapper.codeOf(new Error('plain'))).assertEqual(AppErrorCode.None);
    });
    it('conflictNameWithSuffix_handlesExtension', 0, () => {
      expect(conflictNameWithSuffix('IMG.jpg', ' (conflict 1)')).assertEqual('IMG (conflict 1).jpg');
      expect(conflictNameWithSuffix('README', ' (conflict 1)')).assertEqual('README (conflict 1)');
      expect(conflictNameWithSuffix('a.b.c', ' (冲突 2)')).assertEqual('a.b (冲突 2).c');
    });
    it('appError_classifiesHttpStatus', 0, () => {
      expect(AppError.kindOfStatus(401)).assertEqual(UiErrorKind.Unauthorized);
      expect(AppError.kindOfStatus(403)).assertEqual(UiErrorKind.Forbidden);
      expect(AppError.kindOfStatus(404)).assertEqual(UiErrorKind.NotFound);
      expect(AppError.kindOfStatus(409)).assertEqual(UiErrorKind.Conflict);
      expect(AppError.kindOfStatus(429)).assertEqual(UiErrorKind.RateLimit);
      expect(AppError.kindOfStatus(503)).assertEqual(UiErrorKind.Server);
      expect(AppError.kindOfStatus(418)).assertEqual(UiErrorKind.Unknown);
    });
    it('filePermissions_emptyAndStatusOnlyAreUnknown', 0, () => {
      expect(canRead('')).assertEqual(true);
      expect(canDelete('')).assertEqual(true);
      expect(canRead('S M')).assertEqual(true);
      expect(canDelete('s,m')).assertEqual(true);
      expect(canRead('G')).assertEqual(true);
      expect(canRead('D')).assertEqual(false);
    });
    it('filePermissions_normalizesAndMapsLetters', 0, () => {
      expect(canRead('r d n v c k')).assertEqual(true);
      expect(canDelete('R D N V C K')).assertEqual(true);
      expect(canRename('R D N')).assertEqual(true);
      expect(canMove('R D N V')).assertEqual(true);
      expect(canCreateFile('R C')).assertEqual(true);
      expect(canCreateFolder('R K')).assertEqual(true);
      expect(canCreateFolder('R C')).assertEqual(true);
      expect(canCreateFolder('R')).assertEqual(false);
      expect(canCreateAny('R K')).assertEqual(true);
      expect(canCreateAny('R')).assertEqual(false);
    });
    it('receivedShare_respectsMountTypeAndOwner', 0, () => {
      const account: CloudAccount = createEmptyAccount();
      account.userId = 'alice';
      expect(isReceivedShare('bob', 'S', false, 'shared', account)).assertEqual(true);
      expect(isReceivedShare('bob', 'S', false, 'group', account)).assertEqual(false);
      expect(isReceivedShare('', 'S', true, '', account)).assertEqual(true);
      expect(isReceivedShare('', '', false, '', account)).assertEqual(false);
      expect(isReceivedShare('alice', 'S', false, '', account)).assertEqual(false);
      expect(isReceivedShare('alice', 'S', true, '', account)).assertEqual(false);
      expect(isReceivedShare('bob', 'S', false, '', account)).assertEqual(true);
    });
    it('canShare_respectsCapabilityReshareAndEncryption', 0, () => {
      const account: CloudAccount = createEmptyAccount();
      account.userId = 'alice';
      expect(canShare('alice', 'R', false, '', account, false, true)).assertEqual(false);
      expect(canShare('alice', 'R', false, '', account, true, true, true)).assertEqual(false);
      expect(canShare('bob', 'S', false, 'shared', account, true, false)).assertEqual(false);
      expect(canShare('alice', 'R', false, '', account, true, false)).assertEqual(true);
      expect(canShare('bob', 'S', false, 'shared', account, true, true)).assertEqual(true);
    });
    it('albumRoles_distinguishCollaboratorAndOwner', 0, () => {
      const album = createEmptyPhotoAlbum();
      album.isShared = true;
      album.isOwnedByMe = false;
      expect(albumSharedWithMe(album)).assertEqual(true);
      expect(albumSharedByMe(album)).assertEqual(false);
      album.isOwnedByMe = true;
      expect(albumSharedWithMe(album)).assertEqual(false);
      expect(albumSharedByMe(album)).assertEqual(true);
      album.isShared = false;
      expect(albumSharedWithMe(album)).assertEqual(false);
      expect(albumSharedByMe(album)).assertEqual(false);
      album.sharedHome = true;
      expect(albumSharedWithMe(album)).assertEqual(true);
      expect(albumSharedByMe(album)).assertEqual(false);
    });
    it('albumIdentity_prefersHrefAndSeparatesHomes', 0, () => {
      const own = createEmptyPhotoAlbum();
      own.name = 'Trip';
      own.href = '/remote.php/dav/photos/u/albums/Trip/';
      const shared = createEmptyPhotoAlbum();
      shared.name = 'Trip';
      shared.href = '/remote.php/dav/photos/u/sharedalbums/Trip/';
      shared.sharedHome = true;
      expect(albumKeyOf(own)).assertEqual('/remote.php/dav/photos/u/albums/Trip/');
      expect(albumKeyOf(own) === albumKeyOf(shared)).assertEqual(false);
      const legacyShared = createEmptyPhotoAlbum();
      legacyShared.name = 'Trip';
      legacyShared.sharedHome = true;
      expect(albumKeyOf(legacyShared)).assertEqual('sharedalbums:Trip');
      const legacyOwn = createEmptyPhotoAlbum();
      legacyOwn.name = 'Trip';
      expect(albumKeyOf(legacyOwn)).assertEqual('albums:Trip');
    });
    it('albumHomeHref_matchesOnlyCollectionRoots', 0, () => {
      expect(isAlbumHomeHref('/remote.php/dav/photos/u/albums/')).assertEqual(true);
      expect(isAlbumHomeHref('/remote.php/dav/photos/u/sharedalbums')).assertEqual(true);
      expect(isAlbumHomeHref('/nextcloud/remote.php/dav/photos/u/albums')).assertEqual(true);
      expect(isAlbumHomeHref('')).assertEqual(false);
      expect(isAlbumHomeHref('/remote.php/dav/files/u/albums')).assertEqual(false);
      expect(isAlbumHomeHref('/remote.php/dav/photos/u/albums/albums/')).assertEqual(false);
      expect(isAlbumHomeHref('/remote.php/dav/photos/u/albums/sharedalbums/')).assertEqual(false);
      expect(isAlbumHomeHref('/remote.php/dav/photos/u/sharedalbums/sharedalbums/')).assertEqual(false);
    });
    it('albumSortDate_fallsBackToDateRange', 0, () => {
      const album = createEmptyPhotoAlbum();
      album.modifiedAt = 5000;
      album.endDate = 20;
      expect(albumSortDateOf(album)).assertEqual(5000);
      album.modifiedAt = 0;
      album.startDate = 10;
      expect(albumSortDateOf(album)).assertEqual(20000);
      album.endDate = 0;
      expect(albumSortDateOf(album)).assertEqual(10000);
      album.startDate = 0;
      album.createdAt = 7000;
      expect(albumSortDateOf(album)).assertEqual(7000);
    });
    it('albumPhotoDisplayName_prefersServerNameAndStripsPrefix', 0, () => {
      const file = createEmptyCloudFile();
      file.fileId = '310561';
      file.name = '310561-Birdie.jpg';
      expect(albumPhotoDisplayName(file)).assertEqual('Birdie.jpg');
      file.displayName = 'Birdie original.jpg';
      expect(albumPhotoDisplayName(file)).assertEqual('Birdie original.jpg');
      const plain = createEmptyCloudFile();
      plain.name = 'README.txt';
      expect(albumPhotoDisplayName(plain)).assertEqual('README.txt');
    });
    it('albumFavoritePermission_respectsOwnership', 0, () => {
      const account: CloudAccount = createEmptyAccount();
      account.userId = 'alice';
      const ownAlbum = createEmptyPhotoAlbum();
      const shared = createEmptyPhotoAlbum();
      shared.sharedHome = true;
      const file = createEmptyCloudFile();
      expect(canFavoriteAlbumPhoto(file, ownAlbum, account)).assertEqual(true);
      expect(canFavoriteAlbumPhoto(file, shared, account)).assertEqual(false);
      file.originalPath = 'Photos/Bird.jpg';
      expect(canFavoriteAlbumPhoto(file, shared, account)).assertEqual(true);
      file.originalPath = '';
      file.ownerId = 'alice';
      expect(canFavoriteAlbumPhoto(file, shared, account)).assertEqual(true);
      file.ownerId = 'apptest';
      expect(canFavoriteAlbumPhoto(file, shared, account)).assertEqual(false);
    });
  });
}
